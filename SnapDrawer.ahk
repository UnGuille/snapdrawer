; SnapDrawer: every screenshot Windows saves gets filed in its folder.
; Works with Win+Shift+S, Print Screen and Win+Print Screen, because it watches the folder where Windows saves them.
; (Snipping Tool must have "Automatically save original screenshots" turned on.)
#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent

; Publish.cmd changes the version; there is no need to edit it by hand.
global APP_VERSION := "1.0.0"
global REPO := "UnGuille/snapdrawer"
global VERSION_URL := "https://api.github.com/repos/" REPO "/releases/latest"
global DOWNLOADS_URL := "https://github.com/" REPO "/releases/download/"

; Settings live outside the script so an update never erases them.
global DATA_DIR := A_AppData "\SnapDrawer"
DirCreate(DATA_DIR)
; Folder where Windows saves screenshots. Every subfolder you create there shows up in the panel.
global SHOTS_DIR := Setting("folder", "") || ScreenshotsFolder()
; Key that opens the folder picker while the panel is visible.
global PICK_KEY := Setting("key", "Space")
; Seconds you have to choose. If you don't, the screenshot goes to the folder of its month (2026-12).
global PICK_SECONDS := Setting("seconds", "6")
if !(IsNumber(PICK_SECONDS) && PICK_SECONDS >= 1)
    PICK_SECONDS := 6

global C := {bg: 0xFF181818, field: 0xFF0F0F0F, chip: 0xFF272727, hover: 0xFF3F3F3F, line: 0x1AFFFFFF
    , text: 0xFFF1F1F1, text2: 0xFFAAAAAA, text3: 0xFF717171, brand: 0xFFFF0033, brandStrong: 0xFFE6002E}
global FONT := "Segoe UI", FONT_BOLD := "Segoe UI Semibold", FONT_ICONS := "Segoe MDL2 Assets"
global UPDATE_MENU := "Check for updates"
global PANEL_W := 440, SHADOW := 18, MAX_ROWS := 6, SCALE := A_ScreenDPI / 96
global ORGANIZED_LOG := DATA_DIR "\organized.txt"

global G := 0                 ; GDI+ surface being drawn on
global known := Map()         ; screenshots already seen
global queue := []            ; new screenshots waiting for their turn
global keyboard := 0          ; InputHook while you pick a folder
global request := 0           ; GitHub query in progress
global newVersion := 0        ; newer version found: {version, url, sha}
; Panel state. mode: "" (hidden), capture, pick, done, confirm, update, notice
global P := {mode: "", path: "", filed: false, thumb: 0, zones: [], mx: -1, my: -1, x: 0, y: 0
    , typed: "", sel: 1, start: 0, end: 0, lastTick: 0, title: "", detail: "", items: []}

DirCreate(SHOTS_DIR)
global hGdiplus := DllCall("LoadLibrary", "Str", "gdiplus", "Ptr"), gdipToken := 0
gdipInput := Buffer(24, 0)
NumPut("UInt", 1, gdipInput)
DllCall("gdiplus\GdiplusStartup", "UPtr*", &gdipToken, "Ptr", gdipInput, "Ptr", 0)

; Borderless window that never takes focus away from what you are doing.
global Panel := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x80000 +E0x08000000", "SnapDrawer")
OnMessage(0x0200, OnMouseMoved)
OnMessage(0x02A3, OnMouseLeft)
OnMessage(0x0202, OnClickReleased)
OnMessage(0x020A, OnWheel)
OnMessage(0x0020, OnCursorAsked)

HotIf((*) => P.mode = "capture")
try Hotkey(PICK_KEY, (*) => OpenPicker())
catch {   ; the key in the settings does not exist
    PICK_KEY := "Space"
    Hotkey(PICK_KEY, (*) => OpenPicker())
}
HotIf()

SetUpTray()
for name in LooseScreenshots()
    known[name] := true
; Windows tells us when a file appears, so the folder is not read over and over.
global hChanges := DllCall("FindFirstChangeNotification", "Str", SHOTS_DIR, "Int", 0, "UInt", 1, "Ptr")
SetTimer(Watch, 250)
OnExit(CleanUp)

; Looks for updates once a day (every hour it checks whether it is time).
SetTimer(CheckIfDue, 3600000)
SetTimer(CheckIfDue, -10000)
NotifyIfUpdated()

; ==================== Detecting screenshots ====================

ScreenshotsFolder() {
    id := Buffer(16), ptr := 0, path := ""
    DllCall("ole32\CLSIDFromString", "Str", "{B7BEDE81-DF94-4682-A7D8-57A52620B86F}", "Ptr", id)   ; Screenshots
    if DllCall("shell32\SHGetKnownFolderPath", "Ptr", id, "UInt", 0x4000, "Ptr", 0, "Ptr*", &ptr) = 0
        path := StrGet(ptr, "UTF-16")
    DllCall("ole32\CoTaskMemFree", "Ptr", ptr)
    if (path = "")
        path := RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders", "My Pictures") "\Screenshots"
    return path
}

; The names Windows gives them in English and in Spanish.
IsScreenshot(name) => RegExMatch(name, "i)^(Screenshot|Captura de pantalla)\b.*\.(png|jpe?g)$")

; Screenshots that have no folder yet.
LooseScreenshots() {
    list := []
    Loop Files, SHOTS_DIR "\*.*", "F"
        if IsScreenshot(A_LoopFileName)
            list.Push(A_LoopFileName)
    return list
}

Watch() {
    if DllCall("WaitForSingleObject", "Ptr", hChanges, "UInt", 0) = 0 {
        DllCall("FindNextChangeNotification", "Ptr", hChanges)
        for name in LooseScreenshots() {
            if known.Has(name)
                continue
            known[name] := true
            path := SHOTS_DIR "\" name
            ; Only fresh ones: if you move an old one back by hand, it is left alone.
            try if DateDiff(A_Now, FileGetTime(path, "C"), "Seconds") < 120
                queue.Push(path)
        }
    }
    ; While you are picking or answering, the next screenshot waits.
    if (!queue.Length || P.mode = "pick" || P.mode = "confirm")
        return
    if !FileExist(queue[1]) {
        queue.RemoveAt(1)
        return
    }
    if !FileReady(queue[1])
        return
    if (P.mode = "capture")
        FileInMonth()
    ShowCapture(queue.RemoveAt(1))
}

; false while Windows is still writing it.
FileReady(path) {
    try {
        f := FileOpen(path, "r-w")
        ready := f.Length > 0
        f.Close()
        return ready
    }
    return false
}

; ==================== Moving files ====================

; Automatic folder: the month the screenshot was taken.
MonthOf(path) => FormatTime(FileGetTime(path, "C"), "yyyy-MM")

; Your folders, most recently used first. Month folders are not listed.
Folders(search := "") {
    list := []
    Loop Files, SHOTS_DIR "\*", "D" {
        if (A_LoopFileName ~= "^\d{4}-\d{2}$" || (search != "" && !InStr(A_LoopFileName, search, "Locale")))
            continue
        i := 1
        while (i <= list.Length && list[i].date >= A_LoopFileTimeModified)
            i++
        list.InsertAt(i, {name: A_LoopFileName, date: A_LoopFileTimeModified, isNew: false})
    }
    return list
}

FreePath(folder, file) {
    SplitPath(file, , , &ext, &name)
    path := folder "\" name "." ext, n := 2
    while FileExist(path)
        path := folder "\" name " (" n++ ")." ext
    return path
}

; Moves a file into a subfolder and returns its new path ("" if it failed).
MoveInto(path, folder) {
    target := SHOTS_DIR "\" folder
    SplitPath(path, &file, &current)
    if (current = target)
        return path
    try {
        DirCreate(target)
        moved := FreePath(target, file)
        FileMove(path, moved)
        return moved
    }
    return ""
}

FileInMonth() {
    if !P.filed
        try MoveInto(P.path, MonthOf(P.path))
    HidePanel()
}

FileIn(folder) {
    moved := MoveInto(P.path, folder)
    if (moved = "") {
        Notify("Couldn't move the screenshot", "It is still in your screenshots folder.")
        return
    }
    P.path := moved, P.filed := true, P.title := "Saved in " folder
    SetMode("done", 3.5)
}

; ==================== Older screenshots ====================

AskOrganize(*) {
    if (P.mode = "capture" || P.mode = "pick")
        FileInMonth()
    n := LooseScreenshots().Length
    if !n {
        Notify("Everything is in order", "There are no screenshots without a folder.")
        return
    }
    P.title := "Organize " Count(n) "?"
    P.detail := "By month. You can undo it."
    SetMode("confirm")
}

OrganizeOlder() {
    HidePanel()
    moved := 0, failed := 0, text := ""
    for name in LooseScreenshots() {
        path := SHOTS_DIR "\" name, target := ""
        ; The date in the name is the reliable one; the file's can change when it is copied.
        try target := MoveInto(path, RegExMatch(name, "(\d{4}-\d{2})-\d{2}", &m) ? m[1] : MonthOf(path))
        if (target = "")
            failed++
        else
            moved++, text .= path "|" target "`n"
    }
    if moved {
        try FileDelete(ORGANIZED_LOG)
        FileAppend(text, ORGANIZED_LOG, "UTF-8")
    }
    Notify(Count(moved) " organized", failed ? failed " couldn't be moved." : "They are grouped by month.")
}

UndoOrganize(*) {
    if (P.mode = "capture" || P.mode = "pick")
        FileInMonth()
    if !FileExist(ORGANIZED_LOG) {
        Notify("Nothing to undo", "You haven't organized older screenshots yet.")
        return
    }
    n := 0, pending := ""
    Loop Parse, FileRead(ORGANIZED_LOG, "UTF-8"), "`n", "`r" {
        pair := StrSplit(A_LoopField, "|")
        if (pair.Length != 2 || !FileExist(pair[2]))
            continue
        SplitPath(pair[1], &name)
        known[name] := true
        try {
            FileMove(pair[2], pair[1])
            n++
            SplitPath(pair[2], , &folder)
            try DirDelete(folder)   ; only deleted if it ended up empty
        } catch
            pending .= A_LoopField "`n"
    }
    FileDelete(ORGANIZED_LOG)
    if (pending != "")
        FileAppend(pending, ORGANIZED_LOG, "UTF-8")
    Notify(Count(n) " put back", "They are where they were before.")
}

Count(n) => n (n = 1 ? " screenshot" : " screenshots")

; ==================== Panel ====================

ShowCapture(path) {
    FreeThumb()
    P.path := path, P.filed := false
    P.thumb := MakeThumb(path, 78, 52)
    SetMode("capture", PICK_SECONDS)
}

Notify(title, detail) {
    P.title := title, P.detail := detail
    SetMode("notice", 3.5)
}

; Notifies without losing the screenshot that was in the panel.
NotifySafely(title, detail) {
    if (P.mode = "capture" || P.mode = "pick")
        FileInMonth()
    Notify(title, detail)
}

OpenPicker() {
    global keyboard
    P.typed := ""
    RefreshItems()
    SetMode("pick", 30)
    ; The keyboard types into the panel without taking focus from your window.
    keyboard := InputHook("L1000")
    keyboard.KeyOpt("{Enter}{NumpadEnter}{Esc}{Up}{Down}{Tab}{Backspace}", "NS")
    keyboard.OnChar := OnTyped
    keyboard.OnKeyDown := OnKeyPressed
    keyboard.Start()
}

ReleaseKeyboard() {
    global keyboard
    if keyboard
        keyboard.Stop()
    keyboard := 0
}

SetMode(mode, seconds := 0) {
    ReleaseKeyboard()
    if (P.mode = "") {   ; appears on the screen where the mouse is
        CoordMode("Mouse", "Screen")
        MouseGetPos(&mx, &my)
        MonitorGetWorkArea(, &x1, &y1, &x2, &y2)
        Loop MonitorGetCount() {
            MonitorGet(A_Index, &left, &top, &right, &bottom)
            if (mx >= left && mx < right && my >= top && my < bottom)
                MonitorGetWorkArea(A_Index, &x1, &y1, &x2, &y2)
        }
        P.x := (x1 + x2) // 2, P.y := y2 - Round(20 * SCALE)
        P.mx := P.my := -1
    }
    P.mode := mode, P.start := P.lastTick := A_TickCount
    P.end := seconds ? A_TickCount + seconds * 1000 : 0
    Draw()
    Panel.Show("NA")
    SetTimer(Tick, 33)
}

HidePanel() {
    ReleaseKeyboard()
    SetTimer(Tick, 0)
    P.mode := ""
    Panel.Hide()
    FreeThumb()
}

; Same as the X: the screenshot is never lost, it goes to its month.
Dismiss() {
    if (P.mode = "capture" || P.mode = "pick")
        FileInMonth()
    else
        HidePanel()
}

Tick() {
    now := A_TickCount
    if (P.end && P.mx >= 0)   ; time stops while the mouse is over the panel
        P.start += now - P.lastTick, P.end += now - P.lastTick
    P.lastTick := now
    ; Clicking elsewhere closes the picker, so it doesn't hold on to your keyboard.
    if (P.mode = "pick" && P.mx < 0 && (GetKeyState("LButton", "P") || GetKeyState("RButton", "P")))
        return Dismiss()
    if (P.end && now >= P.end)
        return Dismiss()
    if (P.mode = "capture" || P.mode = "pick")   ; time bar and text cursor
        Draw()
}

RefreshItems() {
    P.items := Folders(P.typed), P.sel := 1
    name := ValidName(P.typed)
    if (name = "")
        return
    for item in P.items
        if (item.name = name)
            return
    P.items.Push({name: name, isNew: true})
}

ValidName(text) => Trim(RegExReplace(text, '[\\/:*?"<>|\x00-\x1F]'), " .")

OnTyped(ih, chars) {
    if (P.mode != "pick")
        return
    Loop Parse, chars {
        if (Ord(A_LoopField) < 32)
            continue
        if (P.typed = "" && A_LoopField ~= "^[1-9]$" && Integer(A_LoopField) <= Min(P.items.Length, MAX_ROWS)) {
            ; Outside the InputHook, so that it can be closed.
            SetTimer(Pick.Bind(Integer(A_LoopField)), -1)
            return
        }
        if (P.typed != "" || A_LoopField != " ")
            P.typed .= A_LoopField
    }
    P.end := A_TickCount + 30000
    RefreshItems()
    Draw()
}

OnKeyPressed(ih, vk, sc) {
    if (P.mode != "pick")
        return
    P.end := A_TickCount + 30000
    switch GetKeyName(Format("vk{:x}sc{:x}", vk, sc)) {
        case "Enter", "NumpadEnter": SetTimer(Pick.Bind(P.sel), -1)
        case "Escape": SetTimer(Dismiss, -1)
        case "Up": MoveSelection(-1)
        case "Down", "Tab": MoveSelection(1)
        case "Backspace":
            P.typed := SubStr(P.typed, 1, -1)
            RefreshItems()
            Draw()
    }
}

MoveSelection(step) {
    if P.items.Length
        P.sel := Mod(P.sel - 1 + step + P.items.Length, P.items.Length) + 1
    Draw()
}

Pick(i) {
    if (P.mode = "pick" && i <= P.items.Length)
        FileIn(P.items[i].name)
}

; ==================== Mouse ====================

OnMouseMoved(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd)
        return
    if (P.mx < 0) {   ; asks to be told when the mouse leaves
        t := Buffer(24, 0)
        NumPut("UInt", 24, "UInt", 2, "Ptr", hwnd, t)
        DllCall("TrackMouseEvent", "Ptr", t)
    }
    P.mx := (lp & 0xFFFF) / SCALE - SHADOW, P.my := ((lp >> 16) & 0xFFFF) / SCALE - SHADOW
    Draw()
}

OnMouseLeft(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd)
        return
    P.mx := P.my := -1
    if (P.mode != "")
        Draw()
}

OnClickReleased(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd)
        return
    x := (lp & 0xFFFF) / SCALE - SHADOW, y := ((lp >> 16) & 0xFFFF) / SCALE - SHADOW
    for z in P.zones
        if Inside(z, x, y) {
            SetTimer(z.action, -1)
            return 0
        }
}

OnWheel(wp, lp, msg, hwnd) {
    if (hwnd = Panel.Hwnd && P.mode = "pick")
        MoveSelection((wp >> 16) & 0x8000 ? 1 : -1)
}

OnCursorAsked(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd)
        return
    hand := false
    for z in P.zones
        hand := hand || Inside(z, P.mx, P.my)
    DllCall("SetCursor", "Ptr", DllCall("LoadCursor", "Ptr", 0, "Ptr", hand ? 32649 : 32512, "Ptr"))
    return true
}

Inside(z, x, y) => x >= z.x && x < z.x + z.w && y >= z.y && y < z.y + z.h

; Registers something clickable and tells whether the mouse is over it.
Zone(x, y, w, h, action) {
    z := {x: x, y: y, w: w, h: h, action: action}
    P.zones.Push(z)
    return Inside(z, P.mx, P.my)
}

; ==================== Drawing ====================

Draw() {
    global G
    ; Nothing may interrupt a drawing halfway: another one would replace its surface.
    before := Critical("On")
    rows := Min(P.items.Length, MAX_ROWS)
    height := P.mode = "capture" ? 136 : P.mode = "pick" ? 106 + Max(rows, 1) * 38 : 76
    pw := Round((PANEL_W + SHADOW * 2) * SCALE), ph := Round((height + SHADOW * 2) * SCALE)

    dc := DllCall("CreateCompatibleDC", "Ptr", 0, "Ptr")
    bi := Buffer(40, 0)
    NumPut("UInt", 40, "Int", pw, "Int", -ph, "UShort", 1, "UShort", 32, bi)
    bmp := DllCall("CreateDIBSection", "Ptr", dc, "Ptr", bi, "UInt", 0, "Ptr*", 0, "Ptr", 0, "UInt", 0, "Ptr")
    previous := DllCall("SelectObject", "Ptr", dc, "Ptr", bmp, "Ptr")
    DllCall("gdiplus\GdipCreateFromHDC", "Ptr", dc, "Ptr*", &G)
    PrepareCanvas(SCALE)
    DllCall("gdiplus\GdipTranslateWorldTransform", "Ptr", G, "Float", SHADOW, "Float", SHADOW, "Int", 0)

    P.zones := []
    Loop 9   ; soft shadow
        Box(-A_Index * 1.6, -A_Index * 1.6 + 4, PANEL_W + A_Index * 3.2, height + A_Index * 3.2, 14 + A_Index * 1.6, 0x09000000)
    Box(0, 0, PANEL_W, height, 14, C.bg, C.line)

    switch P.mode {
        case "capture": DrawCapture(height)
        case "pick": DrawPicker(height, rows)
        case "done": DrawMessage(0xE73E, [["Change", (*) => OpenPicker(), false], ["Show", (*) => ShowInFolder(), false]])
        case "confirm": DrawMessage(0xF12B, [["Organize", (*) => OrganizeOlder(), true], ["Not now", (*) => HidePanel(), false]])
        case "update": DrawMessage(0xE896, [["Update", (*) => InstallUpdate(), true], ["Later", (*) => HidePanel(), false]])
        case "notice": DrawMessage(0xF12B, [])
    }

    DllCall("gdiplus\GdipDeleteGraphics", "Ptr", G)
    pos := Buffer(8), size := Buffer(8), origin := Buffer(8, 0)
    NumPut("Int", P.x - pw // 2, "Int", P.y - ph + Round(SHADOW * SCALE), pos)
    NumPut("Int", pw, "Int", ph, size)
    DllCall("UpdateLayeredWindow", "Ptr", Panel.Hwnd, "Ptr", 0, "Ptr", pos, "Ptr", size, "Ptr", dc
        , "Ptr", origin, "UInt", 0, "UInt*", 0x01FF0000, "UInt", 2)
    DllCall("SelectObject", "Ptr", dc, "Ptr", previous)
    DllCall("DeleteObject", "Ptr", bmp)
    DllCall("DeleteDC", "Ptr", dc)
    Critical(before)
}

DrawCapture(height) {
    if P.thumb
        DrawPhoto(P.thumb, 16, 16, 78, 52, 8)
    else
        Box(16, 16, 78, 52, 8, C.chip)
    DrawText("Screenshot ready", 108, 20, 260, 22, FONT_BOLD, 15, C.text)
    try month := MonthOf(P.path)
    catch
        month := "this month's folder"
    DrawText("Goes to " month "  ·  " PICK_KEY " to choose", 108, 43, 280, 20, FONT, 12.5, C.text2)
    CloseButton()

    ; Your most recent folders, as many as fit, and always "New".
    x := 16, limit := PANEL_W - 16 - 92
    for item in Folders() {
        w := Min(TextWidth(item.name, FONT, 13) + 28, 150)
        if (x + w > limit)
            break
        DrawButton(item.name, x, 84, w, 32, FileIn.Bind(item.name))
        x += w + 8
    }
    over := Zone(x, 84, 84, 32, (*) => OpenPicker())
    Box(x + 0.5, 84.5, 83, 31, 15.5, over ? C.chip : 0, C.line)
    DrawIcon(0xE710, x + 18, 84, 14, 32, 10, C.text2)
    DrawText("New", x + 38, 84, 42, 32, FONT, 13, C.text2)

    ; Time left
    left := Max(0, Min(1, (P.end - A_TickCount) / (P.end - P.start)))
    if (left > 0.01)
        Box(16, height - 8, Max(3, (PANEL_W - 32) * left), 3, 1.5, C.brand)
}

DrawPicker(height, rows) {
    Box(12, 12, PANEL_W - 24, 40, 10, C.field, C.line)
    DrawIcon(0xE721, 24, 12, 18, 40, 13, C.text3)
    if (P.typed = "")
        DrawText("Search or type a new folder", 50, 12, 300, 40, FONT, 14, C.text3)
    else
        DrawText(P.typed, 50, 12, PANEL_W - 100, 40, FONT, 14, C.text)
    if (Mod(A_TickCount - P.start, 1000) < 550)
        Box(50 + (P.typed = "" ? -3 : Min(TextWidth(P.typed, FONT, 14) + 1, PANEL_W - 100)), 23, 1.5, 18, 0.7, C.text)

    from := Max(0, P.sel - rows), y := 60
    if !rows
        DrawText("No folders yet: type a name", 24, y, 340, 38, FONT, 13, C.text2)
    Loop rows {
        i := from + A_Index, item := P.items[i]
        if Zone(12, y, PANEL_W - 24, 38, Pick.Bind(i)) || i = P.sel
            Box(12, y + 1, PANEL_W - 24, 36, 8, C.chip)
        DrawIcon(item.isNew ? 0xE710 : 0xF12B, 24, y, 18, 38, item.isNew ? 11 : 14, i = P.sel ? C.text : C.text2)
        DrawText(item.isNew ? "Create “" item.name "”" : item.name, 50, y, PANEL_W - 110, 38, FONT, 14, C.text)
        if (P.typed = "" && !from)
            DrawText(A_Index, PANEL_W - 44, y, 20, 38, FONT, 12, C.text3, 2)
        y += 38
    }
    try foot := P.filed ? "Esc leaves it where it is" : "Esc sends it to " MonthOf(P.path)
    catch
        foot := "Esc closes"
    DrawText("Enter selects  ·  " foot, 24, height - 36, 340, 24, FONT, 12, C.text3)
}

DrawMessage(symbol, buttons) {
    withPhoto := P.mode = "done" && P.thumb
    if withPhoto
        DrawPhoto(P.thumb, 16, 16, 66, 44, 8)
    else {
        Box(16, 18, 40, 40, 10, C.chip)
        DrawIcon(symbol, 16, 18, 40, 40, 16, C.text, 1)
    }
    x := PANEL_W - 16
    for b in buttons {
        w := TextWidth(b[1], FONT, 13) + 28
        x -= w
        DrawButton(b[1], x, 22, w, 32, b[2], b[3])
        x -= 8
    }
    left := withPhoto ? 96 : 70
    if (P.mode = "done")
        DrawText(P.title, left, 16, x - left, 44, FONT_BOLD, 14, C.text)
    else {
        DrawText(P.title, left, 17, x - left, 22, FONT_BOLD, 14, C.text)
        DrawText(P.detail, left, 38, x - left, 20, FONT, 12, C.text2)
    }
}

ShowInFolder() {
    path := P.path
    HidePanel()
    Run('explorer.exe /select,"' path '"')
}

CloseButton() {
    if Zone(PANEL_W - 40, 12, 28, 28, (*) => Dismiss())
        Box(PANEL_W - 40, 12, 28, 28, 14, C.chip), color := C.text
    else
        color := C.text3
    DrawIcon(0xE711, PANEL_W - 40, 12, 28, 28, 10, color, 1)
}

DrawButton(label, x, y, w, h, action, primary := false) {
    over := Zone(x, y, w, h, action)
    Box(x, y, w, h, h / 2, primary ? (over ? C.brandStrong : C.brand) : over ? C.hover : C.chip)
    DrawText(label, x + 10, y, w - 20, h, FONT, 13, C.text, 1)
}

PrepareCanvas(zoom) {
    DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", G, "Int", 4)
    DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", G, "Int", 4)
    DllCall("gdiplus\GdipSetInterpolationMode", "Ptr", G, "Int", 7)
    DllCall("gdiplus\GdipSetPixelOffsetMode", "Ptr", G, "Int", 4)
    DllCall("gdiplus\GdipScaleWorldTransform", "Ptr", G, "Float", zoom, "Float", zoom, "Int", 0)
}

RoundedPath(x, y, w, h, r) {
    d := Max(0.1, Min(r * 2, w, h)), path := 0
    DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", &path)
    for e in [[x, y, 180], [x + w - d, y, 270], [x + w - d, y + h - d, 0], [x, y + h - d, 90]]
        DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", e[1], "Float", e[2], "Float", d, "Float", d, "Float", e[3], "Float", 90)
    DllCall("gdiplus\GdipClosePathFigure", "Ptr", path)
    return path
}

Box(x, y, w, h, r, fill, border := 0) {
    path := RoundedPath(x, y, w, h, r), brush := 0, pen := 0
    if fill {
        DllCall("gdiplus\GdipCreateSolidFill", "UInt", fill, "Ptr*", &brush)
        DllCall("gdiplus\GdipFillPath", "Ptr", G, "Ptr", brush, "Ptr", path)
        DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
    }
    if border {
        DllCall("gdiplus\GdipCreatePen1", "UInt", border, "Float", 1, "Int", 0, "Ptr*", &pen)
        DllCall("gdiplus\GdipDrawPath", "Ptr", G, "Ptr", pen, "Ptr", path)
        DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
    }
    DllCall("gdiplus\GdipDeletePath", "Ptr", path)
}

; GDI+ fonts are kept, because the panel is redrawn many times per second.
GetFont(family, size) {
    static cache := Map()
    id := family size
    if !cache.Has(id) {
        f := 0, handle := 0
        if DllCall("gdiplus\GdipCreateFontFamilyFromName", "Str", family, "Ptr", 0, "Ptr*", &f)
            DllCall("gdiplus\GdipGetGenericFontFamilySansSerif", "Ptr*", &f)
        DllCall("gdiplus\GdipCreateFont", "Ptr", f, "Float", size, "Int", 0, "Int", 2, "Ptr*", &handle)
        cache[id] := handle
    }
    return cache[id]
}

; A single line, vertically centered, with "…" if it doesn't fit. align: 0 left, 1 center, 2 right
TextFormat(align) {
    static cache := Map()
    if !cache.Has(align) {
        base := 0, f := 0
        DllCall("gdiplus\GdipStringFormatGetGenericTypographic", "Ptr*", &base)
        DllCall("gdiplus\GdipCloneStringFormat", "Ptr", base, "Ptr*", &f)
        DllCall("gdiplus\GdipSetStringFormatFlags", "Ptr", f, "Int", 0x1000 | 0x800)
        DllCall("gdiplus\GdipSetStringFormatAlign", "Ptr", f, "Int", align)
        DllCall("gdiplus\GdipSetStringFormatLineAlign", "Ptr", f, "Int", 1)
        DllCall("gdiplus\GdipSetStringFormatTrimming", "Ptr", f, "Int", 3)
        cache[align] := f
    }
    return cache[align]
}

DrawText(text, x, y, w, h, family, size, color, align := 0) {
    r := Buffer(16), brush := 0
    NumPut("Float", x, "Float", y, "Float", w, "Float", h, r)
    DllCall("gdiplus\GdipCreateSolidFill", "UInt", color, "Ptr*", &brush)
    DllCall("gdiplus\GdipDrawString", "Ptr", G, "Str", String(text), "Int", -1, "Ptr", GetFont(family, size)
        , "Ptr", r, "Ptr", TextFormat(align), "Ptr", brush)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
}

DrawIcon(code, x, y, w, h, size, color, align := 0) => DrawText(Chr(code), x, y, w, h, FONT_ICONS, size, color, align)

TextWidth(text, family, size) {
    r := Buffer(16, 0), m := Buffer(16, 0)
    NumPut("Float", 0, "Float", 0, "Float", 4000, "Float", 100, r)
    DllCall("gdiplus\GdipMeasureString", "Ptr", G, "Str", text, "Int", -1, "Ptr", GetFont(family, size)
        , "Ptr", r, "Ptr", TextFormat(0), "Ptr", m, "Ptr", 0, "Ptr", 0)
    return Ceil(NumGet(m, 8, "Float"))
}

; Draws a thumbnail with rounded corners.
DrawPhoto(thumb, x, y, w, h, r) {
    brush := 0, tw := 0, th := 0
    DllCall("gdiplus\GdipGetImageWidth", "Ptr", thumb, "UInt*", &tw)
    DllCall("gdiplus\GdipGetImageHeight", "Ptr", thumb, "UInt*", &th)
    DllCall("gdiplus\GdipCreateTexture", "Ptr", thumb, "Int", 0, "Ptr*", &brush)
    DllCall("gdiplus\GdipTranslateTextureTransform", "Ptr", brush, "Float", x, "Float", y, "Int", 0)
    DllCall("gdiplus\GdipScaleTextureTransform", "Ptr", brush, "Float", w / tw, "Float", h / th, "Int", 0)
    path := RoundedPath(x, y, w, h, r)
    DllCall("gdiplus\GdipFillPath", "Ptr", G, "Ptr", brush, "Ptr", path)
    DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
    Box(x, y, w, h, r, 0, C.line)
}

; Reduced copy, cropped to the center. Releases the file right away so it can be moved.
MakeThumb(path, w, h) {
    img := 0, thumb := 0, canvas := 0, iw := 0, ih := 0
    if DllCall("gdiplus\GdipCreateBitmapFromFile", "Str", path, "Ptr*", &img)
        return 0
    DllCall("gdiplus\GdipGetImageWidth", "Ptr", img, "UInt*", &iw)
    DllCall("gdiplus\GdipGetImageHeight", "Ptr", img, "UInt*", &ih)
    pw := Round(w * SCALE), ph := Round(h * SCALE), k := Max(pw / iw, ph / ih)
    DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", pw, "Int", ph, "Int", 0, "Int", 0x26200A, "Ptr", 0, "Ptr*", &thumb)
    DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", thumb, "Ptr*", &canvas)
    DllCall("gdiplus\GdipSetInterpolationMode", "Ptr", canvas, "Int", 7)
    DllCall("gdiplus\GdipDrawImageRect", "Ptr", canvas, "Ptr", img, "Float", (pw - iw * k) / 2, "Float", (ph - ih * k) / 2
        , "Float", iw * k, "Float", ih * k)
    DllCall("gdiplus\GdipDeleteGraphics", "Ptr", canvas)
    DllCall("gdiplus\GdipDisposeImage", "Ptr", img)
    return thumb
}

FreeThumb() {
    if P.thumb
        DllCall("gdiplus\GdipDisposeImage", "Ptr", P.thumb)
    P.thumb := 0
}

; ==================== Settings and updates ====================

; Reads a setting; the first time it writes the default value so it can be edited.
Setting(id, default) {
    file := DATA_DIR "\settings.ini"
    value := IniRead(file, "Settings", id, "?")
    if (value = "?") {
        try IniWrite(default, file, "Settings", id)
        return default
    }
    return value
}

CheckIfDue() {
    if (IniRead(DATA_DIR "\state.ini", "State", "last_check", "") != FormatTime(, "yyyyMMdd"))
        CheckForUpdate()
}

; Asks GitHub without freezing the app. manual = you asked from the menu, so it always answers something.
CheckForUpdate(manual := false) {
    global request
    if request {
        request.manual := request.manual || manual
        return
    }
    try {
        web := ComObject("WinHttp.WinHttpRequest.5.1")
        web.Open("GET", VERSION_URL, true)
        web.SetRequestHeader("User-Agent", "SnapDrawer")
        web.Send()
    } catch {
        if manual
            NotifySafely("Couldn't check", "Check your internet connection.")
        return
    }
    request := {web: web, manual: manual, limit: A_TickCount + 15000}
    SetTimer(ReadResponse, 200)
}

ReadResponse() {
    global request, newVersion, UPDATE_MENU
    status := 0, text := ""
    try {
        if !request.web.WaitForResponse(0) {
            if (A_TickCount < request.limit)
                return
        } else
            status := request.web.Status, text := request.web.ResponseText
    }
    SetTimer(ReadResponse, 0)
    manual := request.manual, request := 0
    ; 404 = no version has been published yet.
    if (status != 200 && status != 404) {
        if manual
            NotifySafely("Couldn't check", "Check your internet connection.")
        return   ; the day is not marked: it tries again in an hour
    }
    IniWrite(FormatTime(, "yyyyMMdd"), DATA_DIR "\state.ini", "State", "last_check")
    if (RegExMatch(text, '"tag_name":\s*"v?(\d+(?:\.\d+)*)"', &v) && VerCompare(v[1], APP_VERSION) > 0
        && RegExMatch(text, '"browser_download_url":\s*"([^"]+/SnapDrawer\.ahk)"', &u) && InStr(u[1], DOWNLOADS_URL) = 1
        && RegExMatch(text, '"digest":\s*"sha256:([0-9a-fA-F]{64})"', &h)) {
        newVersion := {version: v[1], url: u[1], sha: h[1]}
        label := "Update to " v[1]
        if (label != UPDATE_MENU) {
            A_TrayMenu.Rename(UPDATE_MENU, label)
            UPDATE_MENU := label
        }
        OfferUpdate()
    } else if manual
        NotifySafely("You're up to date", "You have version " APP_VERSION ".")
}

OfferUpdate() {
    if (P.mode != "") {   ; doesn't interrupt a screenshot
        SetTimer(OfferUpdate, -5000)
        return
    }
    P.title := "Version " newVersion.version " is ready", P.detail := "You have " APP_VERSION "."
    SetMode("update", 15)
}

InstallUpdate() {
    ; Whoever develops SnapDrawer works in a git folder: nothing is overwritten there.
    if DirExist(A_ScriptDir "\.git") {
        NotifySafely("This is your working copy", "Update it with git pull.")
        return
    }
    temp := DATA_DIR "\download.ahk"
    try {
        Download(newVersion.url, temp)
        if (Sha256(temp) != StrLower(newVersion.sha))
            throw Error("The download is incomplete")
        ; If the new version had an error, the one that works stays.
        if RunWait('"' A_AhkPath '" /ErrorStdOut /validate "' temp '"', , "Hide")
            throw Error("The new version doesn't open")
        FileCopy(A_ScriptFullPath, DATA_DIR "\previous-version.ahk", true)
        FileCopy(temp, A_ScriptFullPath, true)
    } catch {
        NotifySafely("Couldn't update", "You still have " APP_VERSION ".")
        return
    } finally
        try FileDelete(temp)
    Reload()
}

NotifyIfUpdated() {
    before := IniRead(DATA_DIR "\state.ini", "State", "version", "")
    if (before = APP_VERSION)
        return
    IniWrite(APP_VERSION, DATA_DIR "\state.ini", "State", "version")
    if (before != "")
        Notify("SnapDrawer was updated", "You now have version " APP_VERSION ".")
}

Sha256(file) {
    data := FileRead(file, "RAW"), h := Buffer(32), text := ""
    if DllCall("bcrypt\BCryptHash", "Ptr", 0x41, "Ptr", 0, "UInt", 0, "Ptr", data, "UInt", data.Size, "Ptr", h, "UInt", 32)
        return ""
    Loop 32
        text .= Format("{:02x}", NumGet(h, A_Index - 1, "UChar"))
    return text
}

; ==================== Tray ====================

SetUpTray() {
    global G
    ; Dark menu, like everything else.
    try {
        ux := DllCall("GetModuleHandle", "Str", "uxtheme", "Ptr") || DllCall("LoadLibrary", "Str", "uxtheme", "Ptr")
        DllCall(DllCall("GetProcAddress", "Ptr", ux, "Ptr", 135, "Ptr"), "Int", 2)
        DllCall(DllCall("GetProcAddress", "Ptr", ux, "Ptr", 136, "Ptr"))
    }
    ; Icon: white folder on red.
    bmp := 0, hIcon := 0
    DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", 32, "Int", 32, "Int", 0, "Int", 0x26200A, "Ptr", 0, "Ptr*", &bmp)
    DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", bmp, "Ptr*", &G)
    PrepareCanvas(1)
    Box(1, 1, 30, 30, 8, C.brand)
    DrawIcon(0xF12B, 0, 0, 32, 32, 18, 0xFFFFFFFF, 1)
    DllCall("gdiplus\GdipDeleteGraphics", "Ptr", G)
    DllCall("gdiplus\GdipCreateHICONFromBitmap", "Ptr", bmp, "Ptr*", &hIcon)
    DllCall("gdiplus\GdipDisposeImage", "Ptr", bmp)
    if hIcon
        TraySetIcon("HICON:" hIcon)

    A_IconTip := "SnapDrawer " APP_VERSION
    m := A_TrayMenu
    m.Delete()
    m.Add("Open my screenshots", (*) => Run(SHOTS_DIR))
    m.Add("Organize older screenshots", AskOrganize)
    m.Add("Undo organizing", UndoOrganize)
    m.Add()
    m.Add("Start with Windows", ToggleStartup)
    if FileExist(StartupLink())
        m.Check("Start with Windows")
    m.Add("Settings", (*) => Run('notepad.exe "' DATA_DIR '\settings.ini"'))
    m.Add(UPDATE_MENU, (*) => newVersion ? InstallUpdate() : CheckForUpdate(true))
    m.Add()
    m.Add("Reload", (*) => Reload())
    m.Add("Exit", (*) => ExitApp())
    m.Default := "Open my screenshots"
}

StartupLink() => A_Startup "\SnapDrawer.lnk"

ToggleStartup(*) {
    if FileExist(StartupLink())
        FileDelete(StartupLink())
    else
        FileCreateShortcut(A_AhkPath, StartupLink(), A_ScriptDir, '"' A_ScriptFullPath '"')
    A_TrayMenu.ToggleCheck("Start with Windows")
}

CleanUp(*) {
    ; If you exit with a screenshot in the panel, it is still filed in its month.
    if (P.mode = "capture" || P.mode = "pick")
        FileInMonth()
    DllCall("FindCloseChangeNotification", "Ptr", hChanges)
    DllCall("gdiplus\GdiplusShutdown", "UPtr", gdipToken)
}
