; SnapDrawer: every screenshot Windows saves gets filed in its folder.
; Works with Win+Shift+S, Print Screen and Win+Print Screen, because it watches the folder where Windows saves them.
; (Snipping Tool must have "Automatically save original screenshots" turned on.)
#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent

; Publish.cmd changes the version; there is no need to edit it by hand.
global APP_VERSION := "1.2.0"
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
global PANEL_W := 440, SHADOW := 18, MAX_ROWS := 6, MAX_ROWS_WIDE := 8, SCALE := A_ScreenDPI / 96
; Colors a folder can have.
global COLORS := [0xFFFF5C5C, 0xFFFF9F43, 0xFFFFD23F, 0xFF4CD97B, 0xFF2DD4BF, 0xFF3EA6FF, 0xFFB18CFF, 0xFFFF7AC6]
global EMOJI_COLS := 10, EMOJI_ROWS := 4
global ORGANIZED_LOG := DATA_DIR "\organized.txt"

global G := 0                 ; GDI+ surface being drawn on
global known := Map()         ; screenshots already seen
global queue := []            ; new screenshots waiting for their turn
global styles := LoadStyles() ; emoji and color of each folder
global pinnedName := IniRead(DATA_DIR "\state.ini", "State", "pinned", "")   ; folder where everything goes until you turn it off
global keyboard := 0          ; InputHook while you pick a folder
global request := 0           ; GitHub query in progress
global newVersion := 0        ; newer version found: {version, url, sha}
; Panel state. mode: "" (hidden), capture, pick, style, done, confirm, update, notice
global P := {mode: "", path: "", filed: false, thumb: 0, zones: [], mx: -1, my: -1, x: 0, y: 0
    , typed: "", sel: 1, start: 0, end: 0, lastTick: 0, title: "", detail: "", items: []
    , folders: [], recent: 0, chips: 0, cols: 1, rows: 1, top: 0, customizing: false, folder: "", back: "", emojis: []
    , clicked: false, rest: 0, mixing: false, pinning: false, drag: "", hue: 0, sat: 0, val: 0}

DirCreate(SHOTS_DIR)
global hGdiplus := DllCall("LoadLibrary", "Str", "gdiplus", "Ptr"), gdipToken := 0
gdipInput := Buffer(24, 0)
NumPut("UInt", 1, gdipInput)
DllCall("gdiplus\GdiplusStartup", "UPtr*", &gdipToken, "Ptr", gdipInput, "Ptr", 0)

; Borderless window that never takes focus away from what you are doing.
global Panel := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x80000 +E0x08000000", "SnapDrawer")
OnMessage(0x0200, OnMouseMoved)
OnMessage(0x02A3, OnMouseLeft)
OnMessage(0x0201, OnClickPressed)
OnMessage(0x0204, OnClickPressed)    ; right click
OnMessage(0x0202, OnClickReleased)
OnMessage(0x0205, OnClickReleased)   ; right click
OnMessage(0x020A, OnWheel)
OnMessage(0x0020, OnCursorAsked)
OnMessage(0x0021, (wp, lp, msg, hwnd) => hwnd = Panel.Hwnd ? 3 : "")   ; clicking the panel doesn't activate it

; Only with the mouse over the panel: if you are typing, the key is yours.
HotIf((*) => P.mode = "capture" && HasKeyboard())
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
    if (!queue.Length || P.mode = "pick" || P.mode = "style" || P.mode = "confirm")
        return
    if !FileExist(queue[1]) {
        queue.RemoveAt(1)
        return
    }
    if !FileReady(queue[1])
        return
    if (P.mode = "capture")
        FileAuto()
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

; Your folders. Month folders are not listed. With only a few, the most recently used go first;
; with many, the 6 most recent go first and the rest from A to Z, so they can be found by eye.
ReadFolders() {
    dates := "", list := [], names := ""
    Loop Files, SHOTS_DIR "\*", "D"
        if !(A_LoopFileName ~= "^\d{4}-\d{2}$")
            dates .= A_LoopFileTimeModified "|" A_LoopFileName "`n"
    dates := RTrim(Sort(dates, "R"), "`n")
    Loop Parse, dates, "`n"
        list.Push({name: SubStr(A_LoopField, 16), isNew: false})
    P.recent := 0
    if (list.Length > MAX_ROWS_WIDE * 2) {
        P.recent := 6
        while (list.Length > 6)
            names .= list.RemoveAt(7).name "`n"
        Loop Parse, RTrim(Sort(names, "CLocale"), "`n"), "`n"
            list.Push({name: A_LoopField, isNew: false})
    }
    P.folders := list
}

; Folders that match what you typed: first those that start like that, then those with a word that does.
FindFolders(search) {
    if (search = "")
        return P.folders.Clone()
    groups := [[], [], []]
    for item in P.folders
        if at := FindText(item.name, search)
            groups[at = 1 ? 1 : InStr(" -_.(", SubStr(item.name, at - 1, 1)) ? 2 : 3].Push(item)
    groups[1].Push(groups[2]*)
    groups[1].Push(groups[3]*)
    return groups[1]
}

; Like InStr, but "robotica" also finds "Robótica".
FindText(text, part) => 1 + DllCall("FindNLSStringEx", "Ptr", 0, "UInt", 0x400030, "Str", text, "Int", -1
    , "Str", part, "Int", -1, "Ptr", 0, "Ptr", 0, "Ptr", 0, "Ptr", 0)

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

; Where a screenshot goes if you don't choose: the pinned folder or, without one, its month.
AutoFolder(path) => Pinned() || MonthOf(path)

; "" if there is none, or if that folder no longer exists.
Pinned() => pinnedName != "" && DirExist(SHOTS_DIR "\" pinnedName) ? pinnedName : ""

; Every screenshot goes to this folder until you change it. "" = turn it off
PinFolder(name) {
    global pinnedName := name
    IniWrite(name, DATA_DIR "\state.ini", "State", "pinned")
    UpdateTrayIcon()
}

FileAuto() {
    if !P.filed
        try MoveInto(P.path, AutoFolder(P.path))
    HidePanel()
}

FileIn(folder) {
    moved := MoveInto(P.path, folder)
    if (moved = "") {
        Notify("Couldn't move the screenshot", "It is still in your screenshots folder.")
        return
    }
    P.path := moved, P.filed := true, P.folder := folder
    SetMode("done", 3.5)
}

; ==================== Older screenshots ====================

AskOrganize(*) {
    if HoldsScreenshot()
        FileAuto()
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
    if HoldsScreenshot()
        FileAuto()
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
    P.customizing := P.pinning := P.clicked := false
    ForgetMouse()
    ; With a pinned folder nothing is asked: it is saved and a small notice tells you.
    if Pinned()
        FileIn(Pinned())
    else
        ShowChips()
}

ShowChips() {
    ReadFolders()
    P.chips := ArrangeChips()
    SetMode("capture", PICK_SECONDS)
}

; The panel has a screenshot that is not in its folder yet.
HoldsScreenshot() => P.mode = "capture" || P.mode = "pick" || P.mode = "style"

; The keyboard is only for the panel while the mouse is over it, or after you click it.
HasKeyboard() => P.mx >= 0 || P.clicked

; If the panel appears right under the mouse, it doesn't count as pointing at it until you move the mouse.
ForgetMouse() {
    P.mx := P.my := -1, P.rest := CursorSpot()
}

CursorSpot() {
    DllCall("GetCursorPos", "Int64*", &spot := 0)
    return spot
}

Notify(title, detail) {
    P.title := title, P.detail := detail
    SetMode("notice", 3.5)
}

; Notifies without losing the screenshot that was in the panel.
NotifySafely(title, detail) {
    if HoldsScreenshot()
        FileAuto()
    Notify(title, detail)
}

; select = folder that starts selected
OpenPicker(select := "") {
    P.typed := "", P.rows := P.top := 0
    ReadFolders()
    P.cols := P.folders.Length > MAX_ROWS ? 2 : 1
    RefreshItems()
    for i, item in P.items
        if (item.name = select)
            P.sel := i
    KeepVisible()
    SetMode("pick", 30)
    SyncKeyboard()
}

; Takes the keyboard or gives it back, depending on where the mouse is.
SyncKeyboard() {
    if !((P.mode = "pick" || P.mode = "style") && HasKeyboard())
        ReleaseKeyboard()
    else if !keyboard
        ListenKeyboard()
}

; The keyboard types into the panel without taking focus from your window.
ListenKeyboard() {
    global keyboard
    keyboard := InputHook("L1000")
    keyboard.KeyOpt("{Enter}{NumpadEnter}{Esc}{Up}{Down}{Left}{Right}{PgUp}{PgDn}{Tab}{Backspace}{F2}{F3}v", "NS")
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
        ForgetMouse()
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
    P.mode := "", P.customizing := P.pinning := P.clicked := P.mixing := false, P.drag := ""
    Panel.Hide()
    FreeThumb()
}

; Same as the X: the screenshot is never lost, it goes to its month.
Dismiss() {
    if HoldsScreenshot()
        FileAuto()
    else
        HidePanel()
}

CursorShows() => HasKeyboard() && Mod(A_TickCount - P.start, 1000) < 550

Tick() {
    now := A_TickCount
    if (P.end && P.mx >= 0)   ; time stops while the mouse is over the panel
        P.start += now - P.lastTick, P.end += now - P.lastTick
    P.lastTick := now
    ; Clicking elsewhere closes the picker, so it doesn't hold on to your keyboard.
    if ((P.mode = "pick" || P.mode = "style") && P.mx < 0 && !P.drag && (GetKeyState("LButton", "P") || GetKeyState("RButton", "P")))
        return Dismiss()
    if (P.end && now >= P.end)
        return Dismiss()
    static cursor := 0
    if (P.mode = "capture" || cursor != CursorShows() && HoldsScreenshot())   ; time bar and text cursor
        cursor := CursorShows(), Draw()
}

RefreshItems() {
    P.items := FindFolders(P.typed), P.sel := 1, P.top := 0
    name := ValidName(P.typed), exists := name = ""
    for item in P.items
        exists := exists || item.name = name
    if !exists
        P.items.Push({name: name, isNew: true})
    if (P.pinning && P.typed = "" && Pinned()) {
        P.items.InsertAt(1, {name: "Turn off (save by month)", isNew: false, off: true})
        P.sel := Min(2, P.items.Length)
    }
    ; The panel grows if it has to, but doesn't shrink while you type: the search box stays still.
    P.rows := Max(P.rows, 1, Min(Ceil(P.items.Length / P.cols), P.cols = 1 ? MAX_ROWS : MAX_ROWS_WIDE))
}

ValidName(text) => Trim(RegExReplace(text, '[\\/:*?"<>|\x00-\x1F]'), " .")

OnTyped(ih, chars) {
    if (P.mode != "pick" && P.mode != "style")
        return
    Loop Parse, chars {
        if (Ord(A_LoopField) < 32)
            continue
        if (P.mode = "pick" && P.typed = "" && A_LoopField ~= "^[1-9]$" && Integer(A_LoopField) <= P.items.Length
            && !NamesWithDigit(A_LoopField)) {
            ; Outside the InputHook, so that it can be closed.
            SetTimer(Pick.Bind(Integer(A_LoopField)), -1)
            return
        }
        if (P.mode = "style" && P.mixing && !(A_LoopField ~= "i)^[0-9a-f]$" && StrLen(P.typed) < 6))
            continue
        if (P.typed != "" || A_LoopField != " ")
            P.typed .= A_LoopField
    }
    TypedChanged()
}

; Whether a folder has a word that starts with that digit ("Trip 2025"): then the digit searches instead of selecting.
NamesWithDigit(digit) {
    for item in P.folders
        if FindText(" " item.name, " " digit)
            return true
    return false
}

TypedChanged() {
    P.end := A_TickCount + 30000
    if (P.mode = "pick")
        RefreshItems()
    else if !P.mixing
        RefreshEmojis()
    else if (StrLen(P.typed) = 6) {
        ReadHsv(color := 0xFF000000 | Integer("0x" P.typed))
        KeepStyle("color", color)
    }
    Draw()
}

OnKeyPressed(ih, vk, sc) {
    if (P.mode != "pick" && P.mode != "style")
        return
    P.end := A_TickCount + 30000
    picking := P.mode = "pick", cols := picking ? P.cols : EMOJI_COLS, rows := picking ? P.rows : EMOJI_ROWS
    switch GetKeyName(Format("vk{:x}sc{:x}", vk, sc)) {
        case "Enter", "NumpadEnter": SetTimer(picking ? Pick.Bind(P.sel) : FinishStyle.Bind(true), -1)
        case "Escape": SetTimer(picking ? Dismiss : FinishStyle.Bind(false), -1)
        case "F2":
            if (picking && P.items.Length && !IsOff(P.items[P.sel]))
                SetTimer(OpenStyle.Bind(P.items[P.sel].name), -1)
        case "F3":
            if picking
                SetTimer(TogglePin.Bind(P.sel), -1)
        case "Up": MoveSelection(-cols)
        case "Down": MoveSelection(cols)
        case "Left": MoveSelection(-1)
        case "Right", "Tab": MoveSelection(1)
        case "PgUp": MoveSelection(-cols * rows)
        case "PgDn": MoveSelection(cols * rows)
        case "Backspace":
            P.typed := SubStr(P.typed, 1, -1)
            TypedChanged()
        case "v":
            if GetKeyState("Ctrl")
                PasteText(Trim(A_Clipboard, " `t`r`n"))
    }
}

PasteText(text) {
    if (P.mode = "pick") {
        P.typed .= SubStr(ValidName(text), 1, 100)
        TypedChanged()
    } else if P.mixing {
        if RegExMatch(text, "i)^#?([0-9a-f]{6})$", &code)
            P.typed := StrUpper(code[1]), TypedChanged()
    } else if (text != "" && StrLen(text) <= 16 && Ord(text) >= 0x203C && !(text ~= "[\w\s|]")) {
        SetStyle("emoji", text)   ; any emoji, even if it is not in the list
    }
}

MoveSelection(step) {
    if (P.mode = "style" && P.mixing)
        return
    n := P.mode = "pick" ? P.items.Length : P.emojis.Length
    if n {
        target := P.sel + step
        if (P.sel = 0)
            P.sel := 1
        else if (Abs(step) = 1)
            P.sel := Mod(target - 1 + n, n) + 1
        else
            P.sel := Max(1, Min(n, target))
        KeepVisible()
    }
    Draw()
}

; Scrolls just enough to see what is selected.
KeepVisible() {
    cols := P.mode = "style" ? EMOJI_COLS : P.cols, rows := P.mode = "style" ? EMOJI_ROWS : P.rows
    row := (P.sel - 1) // cols
    P.top := Max(row - rows + 1, Min(P.top, Max(0, row)))
}

Pick(i) {
    if (P.mode != "pick" || i > P.items.Length)
        return
    if P.pinning
        TogglePin(i)
    else if P.customizing
        OpenStyle(P.items[i].name)
    else
        FileIn(P.items[i].name)
}

; ==================== Pinned folder ====================

; Opens the list to choose where the next screenshots go.
ChoosePinned(*) {
    if HoldsScreenshot()
        FileAuto()
    P.path := "", P.filed := true, P.customizing := false, P.pinning := P.clicked := true
    OpenPicker()
}

IsOff(item) => item.HasOwnProp("off")

; Pins the folder of that row, or turns it off if it already was. If there is a screenshot waiting, it goes there too.
TogglePin(i) {
    if (P.mode != "pick" || i > P.items.Length)
        return
    item := P.items[i]
    if (IsOff(item) || !P.pinning && item.name = Pinned())
        PinFolder("")
    else {
        try DirCreate(SHOTS_DIR "\" item.name)
        catch
            return
        PinFolder(item.name)
        if !(P.pinning || P.customizing)
            return FileIn(item.name)
    }
    if P.pinning
        Notify(Pinned() ? "Now saving in " Pinned() : "Turned off", Pinned() ? "Every screenshot, until you change it." : "Screenshots go by month again.")
    else
        Draw()
}

; From the notice of a screenshot that was just saved.
KeepHere(on) {
    PinFolder(on ? P.folder : "")
    SetMode("done", 3.5)
}

; ==================== Emoji and color of each folder ====================

; One line per folder: name|emoji|color. They only show in SnapDrawer; the real folders don't change.
LoadStyles() {
    list := Map()
    list.CaseSense := "Off"
    if FileExist(DATA_DIR "\folders.txt")
        Loop Parse, FileRead(DATA_DIR "\folders.txt", "UTF-8"), "`n", "`r" {
            part := StrSplit(A_LoopField, "|")
            if (part.Length = 3)
                list[part[1]] := {emoji: part[2], color: IsInteger(part[3]) ? Integer(part[3]) : 0}
        }
    return list
}

StyleOf(name) => styles.Has(name) ? styles[name] : {emoji: "", color: 0}

; Changes the emoji or the color of the open folder; choosing the same one again removes it.
SetStyle(what, value) {
    KeepStyle(what, StyleOf(P.folder).%what% = value ? (what = "emoji" ? "" : 0) : value)
}

KeepStyle(what, value, save := true) {
    style := StyleOf(P.folder)
    style.%what% := value
    styles[P.folder] := style
    if (style.emoji = "" && !style.color)
        styles.Delete(P.folder)
    if save
        SaveStyles()
    P.end := A_TickCount + 30000
    Draw()
}

SaveStyles() {
    text := ""
    for name, s in styles
        text .= name "|" s.emoji "|" s.color "`n"
    try {
        FileOpen(DATA_DIR "\folders.tmp", "w", "UTF-8").Write(text)
        FileMove(DATA_DIR "\folders.tmp", DATA_DIR "\folders.txt", true)
    }
    if (P.folder = Pinned())
        UpdateTrayIcon()
}

CustomizeFolders(*) {
    if HoldsScreenshot()
        FileAuto()
    P.path := "", P.filed := true, P.pinning := false, P.customizing := P.clicked := true
    OpenPicker()
}

OpenStyle(name) {
    if !DirExist(SHOTS_DIR "\" name)
        try DirCreate(SHOTS_DIR "\" name)
        catch
            return
    P.back := P.mode, P.folder := name, P.typed := "", P.mixing := false
    RefreshEmojis()
    SetMode("style", 30)
    SyncKeyboard()
}

; Goes back to where you were. choose = also puts the selected emoji (Enter)
FinishStyle(choose) {
    if (P.mode != "style")
        return
    if P.mixing
        return ToggleMixer()
    if (choose && P.sel && P.emojis[P.sel] != StyleOf(P.folder).emoji)
        SetStyle("emoji", P.emojis[P.sel])
    if (P.back = "capture")
        ShowChips()
    else
        OpenPicker(P.folder)
}

; Emojis that match what you typed. Without typing, first the ones that go with the folder's name.
RefreshEmojis() {
    words := P.typed != "" ? [P.typed] : StrSplit(P.folder, [" ", "-", "_", "."])
    first := [], others := []
    for e in EmojiList() {
        match := false
        for word in words
            match := match || (P.typed != "" || StrLen(word) > 2) && FindText(e.words, " " word)
        (match ? first : others).Push(e.emoji)
    }
    if (P.typed = "")
        first.Push(others*)
    P.emojis := first, P.top := 0, P.sel := P.typed != "" && first.Length ? 1 : 0
}

; The words are what you can search, in English and in Spanish.
EmojiList() {
    static list := []
    if list.Length
        return list
    text := "
    (
⛏️ minecraft mine pick mina pico
🎮 game games gaming play juego juegos steam xbox control
🕹️ arcade retro joystick
🎬 video videos movie film pelicula peliculas cine youtube
🎥 camera record recording camara grabar
📺 tv series stream television
📷 photo photos picture foto fotos camera camara
🖼️ image images art thumbnail imagen imagenes miniatura miniaturas arte
🎨 design paint draw diseño pintar dibujo dibujos arte
✏️ pencil write edit lapiz escribir editar
📝 notes homework memo notas tarea tareas apuntes examen examenes
📚 books study class classes libros estudio clase clases escuela historia
📖 book read reading libro leer lectura
🎓 school university degree escuela universidad graduacion clases
🏫 school building escuela colegio
🧮 math calculator matematicas calculo
📐 geometry ruler math geometria regla matematicas
🧪 chemistry lab test quimica laboratorio prueba pruebas
🔬 science biology ciencia biologia microscopio
🔭 astronomy space telescope astronomia fisica
⚛️ physics atom react fisica atomo
🧬 dna genetics biology biologia genetica
🤖 robot robots robotics ai robotica ia
💡 idea ideas light electric luz foco circuito circuitos
🔌 plug electric circuit enchufe electronica circuito circuitos arduino
🔋 battery bateria pila
⚡ energy fast power energia rapido electricidad
🔧 tool fix repair herramienta arreglar taller
🛠️ tools build project herramientas proyecto proyectos
⚙️ settings config gear ajustes configuracion
💻 laptop computer code programming computadora codigo programacion
🖥️ desktop computer pc screen pantalla computadora escritorio
⌨️ keyboard teclado
🖱️ mouse raton
📱 phone mobile app apps celular telefono movil
💾 save disk database guardar disco base datos
🗄️ database archive files base datos archivo archivos
🌐 web internet site browser pagina sitio navegador
🐛 bug bugs error errors errores
⚠️ warning alert error aviso alerta errores
🔒 private security password privado seguridad
🔑 key password access llave clave acceso
💬 chat messages conversation mensajes conversacion whatsapp discord
📧 email mail correo
📣 marketing ads announcement anuncio anuncios publicidad
📌 pin important fijado importante
⭐ star favorite favorites estrella favorito favoritos
❤️ love heart amor corazon
🔥 fire hot best fuego mejor
✨ sparkle new magic nuevo magia galia
🚀 launch rocket project lanzamiento cohete proyecto proyectos
🏆 trophy win award trofeo premio ganar
🎯 goal target meta objetivo
✅ done check ready listo hecho terminado
⏳ pending wait pendiente pendientes espera
📅 calendar date event calendario fecha evento
📈 chart stats growth grafica graficas estadisticas crecimiento
📊 chart data report datos reporte presentacion
💼 work job office business trabajo oficina negocio
🏢 company office empresa oficina
💰 money finance dinero finanzas ahorro
🏦 bank banco
🧾 receipt receipts invoice invoices recibo recibos factura facturas
💳 card payment payments tarjeta pago pagos
🛒 shopping cart buy compras carrito comprar
🛍️ shop store tienda compras
📦 package shipping order paquete envio pedido pedidos
📁 folder files carpeta archivos
🗂️ organize files references organizar referencias
📎 attachment clip adjunto referencia referencias
🔗 link links enlace enlaces
📍 place location map lugar ubicacion mapa
🗺️ map maps mapa mapas
✈️ travel trip flight viaje viajes vuelo
🏖️ beach vacation holiday playa vacaciones
🏠 home house casa hogar
🚗 car auto coche carro
🚲 bike bicicleta
🍳 cooking recipe recipes cocina receta recetas
🍕 food pizza comida
🍔 food burger comida hamburguesa
☕ coffee cafe
🎂 birthday cake cumpleaños pastel
🎁 gift present regalo regalos
🎉 party celebration fiesta celebracion
🎵 music song songs musica cancion canciones
🎧 audio headphones podcast musica audifonos
🎤 voice microphone voz microfono
🎸 guitar band guitarra banda
💪 gym exercise fitness ejercicio gimnasio
⚽ football soccer sport sports futbol deporte deportes
🏀 basketball baloncesto basquet
🩺 health doctor medical salud medico
💊 medicine pill medicina pastilla
👕 clothes fashion ropa moda
👨‍👩‍👧 family familia
👥 people team friends personas equipo amigos
🙂 smile me sonrisa personal
😂 memes meme funny lol gracioso risa
💀 skull dead calavera muerte
👻 ghost halloween fantasma
👽 alien extraterrestre
🐶 dog perro
🐱 cat gato
🐾 pet pets mascota mascotas animales
🐧 linux penguin pinguino
🐍 python snake serpiente
🦊 fox firefox zorro
🌱 plant nature planta plantas naturaleza
🌳 tree arbol bosque
🌸 flower flor flores
🌙 night moon noche luna
☀️ sun day sol dia
🌈 rainbow arcoiris
🌎 world earth geography mundo tierra geografia
🗣️ language english speak idioma ingles hablar
📰 news article noticias articulo
⚖️ law legal ley derecho
🧩 puzzle plugin rompecabezas extension
🎲 dice random dado azar
🃏 cards cartas
🧱 brick blocks build ladrillo bloques construir
🗡️ sword weapon espada arma
🛡️ shield defense escudo
🏰 castle castillo
💎 diamond gem diamante
🗑️ trash old basura viejo borrar
❓ question help duda dudas pregunta ayuda
    )"
    Loop Parse, text, "`n", "`r" {
        at := InStr(A_LoopField, " ")
        list.Push({emoji: Trim(SubStr(A_LoopField, 1, at - 1)), words: SubStr(A_LoopField, at)})
    }
    return list
}

; ==================== Mouse ====================

OnMouseMoved(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd || P.mx < 0 && CursorSpot() = P.rest)
        return
    if (P.mx < 0) {   ; asks to be told when the mouse leaves
        t := Buffer(24, 0)
        NumPut("UInt", 24, "UInt", 2, "Ptr", hwnd, t)
        DllCall("TrackMouseEvent", "Ptr", t)
    }
    ; Signed, because while dragging the mouse can go past the edge.
    P.mx := (lp << 48 >> 48) / SCALE - SHADOW, P.my := (lp << 32 >> 48) / SCALE - SHADOW
    if P.drag {
        P.mx := Max(0, P.mx)
        return DragColor()
    }
    SyncKeyboard()
    Draw()
}

OnMouseLeft(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd || P.drag)
        return
    P.mx := P.my := -1
    SyncKeyboard()
    if (P.mode != "")
        Draw()
}

; After a click the keyboard stays in the panel, until you click somewhere else.
OnClickPressed(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd)
        return
    P.clicked := true, P.rest := 0
    OnMouseMoved(wp, lp, msg, hwnd)
    if (msg = 0x0201 && P.mode = "style" && P.mixing) {
        x := (lp & 0xFFFF) / SCALE - SHADOW, y := ((lp >> 16) & 0xFFFF) / SCALE - SHADOW
        P.drag := Inside(ShadeArea(), x, y) ? "shade" : y >= 282 && y < 312 ? "hue" : ""
        if P.drag {
            P.mx := x, P.my := y
            DllCall("SetCapture", "Ptr", hwnd)
            DragColor()
        }
    }
}

OnClickReleased(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd)
        return
    if P.drag {
        P.drag := ""
        DllCall("ReleaseCapture")
        SaveStyles()
        return 0
    }
    x := (lp & 0xFFFF) / SCALE - SHADOW, y := ((lp >> 16) & 0xFFFF) / SCALE - SHADOW
    for z in P.zones
        if Inside(z, x, y) {
            if action := msg = 0x0205 ? z.alt : z.action
                SetTimer(action, -1)
            return 0
        }
}

OnWheel(wp, lp, msg, hwnd) {
    if (hwnd != Panel.Hwnd || P.mode != "pick" && P.mode != "style" || P.mixing && P.mode = "style")
        return
    total := P.mode = "pick" ? Ceil(P.items.Length / P.cols) - P.rows : Ceil(P.emojis.Length / EMOJI_COLS) - EMOJI_ROWS
    P.top := Max(0, Min(total, P.top + ((wp >> 16) & 0x8000 ? 1 : -1)))
    Draw()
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

; Registers something clickable and tells whether the mouse is over it. alt = what a right click does
Zone(x, y, w, h, action, alt := 0) {
    z := {x: x, y: y, w: w, h: h, action: action, alt: alt}
    P.zones.Push(z)
    return Inside(z, P.mx, P.my)
}

; ==================== Drawing ====================

Draw() {
    global G
    ; Nothing may interrupt a drawing halfway: another one would replace its surface.
    before := Critical("On")
    switch P.mode {
        case "capture": height := 96 + P.chips.rows * 40
        case "pick": height := 106 + P.rows * 38
        case "style": height := 198 + EMOJI_ROWS * 40
        default: height := 76
    }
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
        case "pick": DrawPicker(height)
        case "style": DrawStyle(height)
        case "done": DrawMessage(0xE73E, [["Change", (*) => OpenPicker(), false]
            , P.folder = Pinned() ? ["Turn off", (*) => KeepHere(false), false] : ["Keep here", (*) => KeepHere(true), false]])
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
    try month := AutoFolder(P.path)
    catch
        month := "this month's folder"
    DrawText("Goes to " month (HasKeyboard() ? "  ·  " PICK_KEY " to choose" : ""), 108, 43, 280, 20, FONT, 12.5, C.text2)
    CloseButton()

    for chip in P.chips.list
        DrawChip(chip.name, chip.x, 84 + chip.row * 40, chip.w)
    x := P.chips.x, y := 84 + (P.chips.rows - 1) * 40, all := P.chips.all
    over := Zone(x, y, 92, 32, (*) => OpenPicker())
    Box(x + 0.5, y + 0.5, 91, 31, 15.5, over ? C.chip : 0, C.line)
    DrawIcon(all ? 0xE721 : 0xE710, x + 16, y, 14, 32, all ? 12 : 10, C.text2)
    DrawText(all ? "All " P.folders.Length : "New", x + 37, y, 52, 32, FONT, 13, C.text2)

    ; Time left
    left := Max(0, Min(1, (P.end - A_TickCount) / (P.end - P.start)))
    if (left > 0.01)
        Box(16, height - 8, Max(3, (PANEL_W - 32) * left), 3, 1.5, C.brand)
}

DrawPicker(height) {
    DrawSearch(12, P.pinning ? "Where should the next screenshots go?" : P.customizing ? "Which folder do you want to customize?" : "Search or type a new folder")
    if !P.items.Length
        DrawText("No folders yet: type a name", 24, 60, 340, 38, FONT, 13, C.text2)
    w := (PANEL_W - 24 - (P.cols - 1) * 4) / P.cols
    Loop P.rows * P.cols {
        i := P.top * P.cols + A_Index
        if (i > P.items.Length)
            break
        item := P.items[i], x := 12 + Mod(A_Index - 1, P.cols) * (w + 4), y := 60 + (A_Index - 1) // P.cols * 38
        off := IsOff(item), isPinned := !off && item.name = Pinned(), edit := off ? 0 : OpenStyle.Bind(item.name)
        onEdit := onPin := false
        if !off {
            onEdit := Zone(x + w - 34, y + 5, 28, 28, edit)
            onPin := Zone(x + w - 62, y + 5, 28, 28, TogglePin.Bind(i))
        }
        over := Zone(x, y, w, 38, Pick.Bind(i), edit), painted := !off && StyleOf(item.name).color
        if (over || i = P.sel)
            Box(x, y + 1, w, 36, 8, C.chip)
        if (item.isNew || off)
            DrawIcon(off ? 0xE787 : 0xE710, x + 8, y + 6, 26, 26, off ? 14 : 11, C.text, 1)
        else
            DrawTile(item.name, x + 8, y + 6, 26), PaintName(item.name, x + 40, y + 4, w - 44, 30, over || i = P.sel)
        DrawText(item.isNew ? "Create “" item.name "”" : item.name, x + 50, y, w - (over && !off ? 114 : 86), 38, FONT, 14, C.text)
        if (over && !off) {   ; pin, and emoji and color
            if (onEdit || onPin)
                Box(x + w - (onEdit ? 34 : 62), y + 5, 28, 28, 14, C.hover)
            DrawIcon(isPinned ? 0xE77A : 0xE718, x + w - 62, y + 5, 28, 28, 13, onPin || painted ? C.text : C.text2, 1)
            DrawIcon(0xE790, x + w - 34, y + 5, 28, 28, 13, onEdit || painted ? C.text : C.text2, 1)
        } else if isPinned
            DrawIcon(0xE840, x + w - 34, y + 5, 28, 28, 13, C.text, 1)
        else if (P.typed = "" && i <= 9 && !NamesWithDigit(i))
            DrawText(i, x + w - 34, y, 28, 38, FONT, 12, painted ? 0xC0FFFFFF : C.text3, 1)
    }
    ; Under the recent ones, from A to Z.
    if (P.typed = "" && P.recent && !P.top && !IsOff(P.items[1]))
        Box(20, 60 + P.recent / P.cols * 38 - 0.5, PANEL_W - 40, 1, 0.5, C.line)
    DrawScroll(60, P.rows * 38, P.rows, Ceil(P.items.Length / P.cols))

    foot := P.pinning ? "Enter keeps saving there  ·  F2 emoji and color  ·  Esc closes"
        : P.customizing ? "Enter customizes  ·  Esc closes"
        : "Enter selects  ·  F2 emoji and color  ·  F3 keep saving here"
    if !HasKeyboard()
        foot := "Point here or click to type"
    DrawText(foot, 24, height - 36, PANEL_W - 48, 24, FONT, 12, C.text3)
}

DrawStyle(height) {
    style := StyleOf(P.folder)
    DrawTile(P.folder, 16, 14, 40)
    w := TextWidth("Done", FONT, 13) + 28
    PaintName(P.folder, 62, 18, Min(TextWidth(P.folder, FONT_BOLD, 15) + 24, PANEL_W - 90 - w), 32)
    DrawText(P.folder, 74, 14, PANEL_W - 114 - w, 40, FONT_BOLD, 15, C.text)
    DrawButton("Done", PANEL_W - 16 - w, 18, w, 32, (*) => (P.mixing := false, FinishStyle(false)), true)

    ; Colors; the first one is "no color".
    Loop COLORS.Length + 1 {
        color := A_Index = 1 ? 0 : COLORS[A_Index - 1], x := 16 + (A_Index - 1) * 38
        over := Zone(x - 5, 64, 38, 34, SetColor.Bind(color))
        if (style.color = color)
            Box(x + 1, 68, 26, 26, 13, 0, C.text)
        size := over ? 22 : 20
        Box(x + 14 - size / 2, 81 - size / 2, size, size, size / 2, color || C.chip, color ? 0 : C.line)
        if !color
            DrawIcon(0xE711, x + 4, 71, 20, 20, 8, C.text2, 1)
    }

    ; The last one is any color you want.
    x := 16 + (COLORS.Length + 1) * 38, own := style.color && !IsPreset(style.color)
    over := Zone(x - 5, 64, 38, 34, ToggleMixer), size := over ? 22 : 20
    if (own || P.mixing)
        Box(x + 1, 68, 26, 26, 13, 0, C.text)
    if own
        Box(x + 14 - size / 2, 81 - size / 2, size, size, size / 2, style.color)
    else
        HueBox(x + 14 - size / 2, 81 - size / 2, size, size, size / 2)
    DrawIcon(0xE710, x + 4, 71, 20, 20, 9, 0xFFFFFFFF, 1)

    if P.mixing
        return DrawMixer(height)
    DrawSearch(106, "Search an emoji")
    if !P.emojis.Length
        DrawText("Not in the list. Copy any emoji and paste it with Ctrl+V.", 24, 154, 380, 40, FONT, 13, C.text2)
    Loop EMOJI_COLS * EMOJI_ROWS {
        i := P.top * EMOJI_COLS + A_Index
        if (i > P.emojis.Length)
            break
        e := P.emojis[i], x := 18 + Mod(A_Index - 1, EMOJI_COLS) * 40, y := 154 + (A_Index - 1) // EMOJI_COLS * 40
        over := Zone(x, y, 40, 40, SetStyle.Bind("emoji", e))
        if (over || i = P.sel || e = style.emoji)
            Box(x + 2, y + 2, 36, 36, 9, over ? C.hover : C.chip, e = style.emoji ? C.text : 0)
        DrawEmoji(e, x + 20, y + 20, 20)
    }
    DrawScroll(154, EMOJI_ROWS * 40, EMOJI_ROWS, Ceil(P.emojis.Length / EMOJI_COLS))
    DrawText(HasKeyboard() ? "Ctrl+V pastes any emoji  ·  Enter finishes  ·  Esc goes back" : "Point here or click to type", 24, height - 36, PANEL_W - 48, 24, FONT, 12, C.text3)
}

; Color picker: a square with the shades, a bar with the hues, and the code to type or paste it.
DrawMixer(height) {
    color := StyleOf(P.folder).color
    Box(12, 106, 170, 40, 10, C.field, C.line)
    DrawText("#", 24, 106, 16, 40, FONT, 14, C.text3)
    DrawText(P.typed = "" ? Format("{:06X}", color & 0xFFFFFF) : P.typed, 38, 106, 130, 40, FONT, 14, P.typed = "" ? C.text2 : C.text)
    if (P.typed != "" && CursorShows())
        Box(39 + TextWidth(P.typed, FONT, 14), 117, 1.5, 18, 0.7, C.text)
    ; Your own colors that other folders already use.
    used := Map(), x := 196
    for name, s in styles {
        if (!s.color || IsPreset(s.color) || used.Has(s.color) || used.Count = 6 || name = P.folder)
            continue
        used[s.color] := true
        size := Zone(x, 109, 34, 34, UseColor.Bind(s.color)) ? 22 : 20
        Box(x + 17 - size / 2, 126 - size / 2, size, size, size / 2, s.color, C.line)
        x += 36
    }

    a := ShadeArea(), b := HueArea()
    GradientBox(a, 10, 0xFFFFFFFF, HsvColor(P.hue, 1, 1), false)
    GradientBox(a, 10, 0x00000000, 0xFF000000, true)
    HueBox(b.x, b.y, b.w, b.h, 7)
    x := a.x + P.sat * a.w, y := a.y + (1 - P.val) * a.h
    Box(x - 9, y - 9, 18, 18, 9, 0xFFFFFFFF), Box(x - 7, y - 7, 14, 14, 7, HsvColor(P.hue, P.sat, P.val))
    x := b.x + 7 + P.hue / 360 * (b.w - 14), y := b.y + b.h / 2
    Box(x - 10, y - 10, 20, 20, 10, 0xFFFFFFFF), Box(x - 8, y - 8, 16, 16, 8, HsvColor(P.hue, 1, 1))
    DrawText(HasKeyboard() ? "Type or paste a color code  ·  Enter goes back to emojis" : "Point here or click to type"
        , 24, height - 36, PANEL_W - 48, 24, FONT, 12, C.text3)
}

ShadeArea() => {x: 18, y: 156, w: PANEL_W - 36, h: 118}
HueArea() => {x: 18, y: 290, w: PANEL_W - 36, h: 14}

IsPreset(color) {
    for preset in COLORS
        if (preset = color)
            return true
    return false
}

ToggleMixer(*) {
    P.mixing := !P.mixing, P.typed := "", P.drag := ""
    if !P.mixing
        RefreshEmojis()
    else if color := StyleOf(P.folder).color
        ReadHsv(color)
    else
        P.hue := 210, P.sat := 0.7, P.val := 1
    P.end := A_TickCount + 30000
    Draw()
}

UseColor(color) {
    ReadHsv(color), P.typed := ""
    KeepStyle("color", color)
}

; Follows the mouse while you drag inside the square or the bar.
DragColor() {
    if (P.drag = "shade")
        a := ShadeArea(), P.sat := Fraction(P.mx, a.x, a.w), P.val := 1 - Fraction(P.my, a.y, a.h)
    else
        a := HueArea(), P.hue := 360 * Fraction(P.mx, a.x + 7, a.w - 14)
    P.typed := "", P.end := A_TickCount + 30000
    KeepStyle("color", HsvColor(P.hue, P.sat, P.val), false)   ; saved when you release
}

Fraction(value, from, size) => Max(0, Min(1, (value - from) / size))

HsvColor(h, s, v) {
    part(n) {
        k := Mod(n + h / 60, 6)
        return Round(255 * (v - v * s * Max(0, Min(k, 4 - k, 1))))
    }
    return 0xFF000000 | part(5) << 16 | part(3) << 8 | part(1)
}

ReadHsv(color) {
    r := (color >> 16 & 255) / 255, g1 := (color >> 8 & 255) / 255, b := (color & 255) / 255
    high := Max(r, g1, b), range := high - Min(r, g1, b)
    P.val := high, P.sat := high ? range / high : 0
    if range   ; grays have no hue: the one you had stays
        P.hue := Mod(60 * (high = r ? (g1 - b) / range + 6 : high = g1 ? (b - r) / range + 2 : (r - g1) / range + 4), 360)
}

GradientBox(a, radius, from, to, vertical) {
    p1 := Buffer(8), p2 := Buffer(8), brush := 0
    NumPut("Float", a.x, "Float", a.y, p1)
    NumPut("Float", vertical ? a.x : a.x + a.w, "Float", vertical ? a.y + a.h : a.y, p2)
    DllCall("gdiplus\GdipCreateLineBrush", "Ptr", p1, "Ptr", p2, "UInt", from, "UInt", to, "Int", 3, "Ptr*", &brush)
    FillAndFree(brush, a.x, a.y, a.w, a.h, radius)
}

; All the hues, from left to right.
HueBox(x, y, w, h, radius) {
    p1 := Buffer(8), p2 := Buffer(8), brush := 0, tones := Buffer(28), spots := Buffer(28)
    NumPut("Float", x, "Float", y, p1), NumPut("Float", x + w, "Float", y, p2)
    Loop 7
        NumPut("UInt", HsvColor((A_Index - 1) * 60, 1, 1), tones, (A_Index - 1) * 4), NumPut("Float", (A_Index - 1) / 6, spots, (A_Index - 1) * 4)
    DllCall("gdiplus\GdipCreateLineBrush", "Ptr", p1, "Ptr", p2, "UInt", 0xFFFF0000, "UInt", 0xFFFF0000, "Int", 3, "Ptr*", &brush)
    DllCall("gdiplus\GdipSetLinePresetBlend", "Ptr", brush, "Ptr", tones, "Ptr", spots, "Int", 7)
    FillAndFree(brush, x, y, w, h, radius)
}

FillAndFree(brush, x, y, w, h, radius) {
    path := RoundedPath(x, y, w, h, radius)
    DllCall("gdiplus\GdipFillPath", "Ptr", G, "Ptr", brush, "Ptr", path)
    DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
}

SetColor(color) {
    if (P.mixing && color)
        return UseColor(color)
    if (color || StyleOf(P.folder).color)
        SetStyle("color", color || StyleOf(P.folder).color)
}

DrawSearch(y, hint) {
    Box(12, y, PANEL_W - 24, 40, 10, C.field, C.line)
    DrawIcon(0xE721, 24, y, 18, 40, 13, C.text3)
    DrawText(P.typed = "" ? hint : P.typed, 50, y, PANEL_W - 100, 40, FONT, 14, P.typed = "" ? C.text3 : C.text)
    if CursorShows()
        Box(50 + (P.typed = "" ? -3 : Min(TextWidth(P.typed, FONT, 14) + 1, PANEL_W - 100)), y + 11, 1.5, 18, 0.7, C.text)
}

; Thin bar that shows how much more there is.
DrawScroll(y, h, rows, total) {
    if (total <= rows)
        return
    size := Max(24, h * rows / total)
    Box(PANEL_W - 8, y + (h - size) * P.top / (total - rows), 3, size, 1.5, C.hover)
}

; The color of a folder goes behind its name.
PaintName(name, x, y, w, h, strong := false) {
    if color := StyleOf(name).color
        Box(x, y, w, h, 8, color & 0xFFFFFF | (strong ? 0x8C000000 : 0x5E000000))
}

; The emoji of a folder, always without color behind it so it stands out.
DrawTile(name, x, y, size) {
    style := StyleOf(name)
    if (style.emoji != "")
        DrawEmoji(style.emoji, x + size / 2, y + size / 2, size * 0.62)
    else
        DrawIcon(0xF12B, x, y, size, size, size * 0.54, C.text2, 1)
}

; Places the folder buttons of the first panel: one row if they all fit, otherwise two.
ArrangeChips() {
    Loop 2 {
        rows := A_Index, list := [], x := 16, row := 0
        for item in P.folders {
            w := Min(TextWidth(item.name, FONT, 13) + 28 + EmojiRoom(item.name), 170)
            if (x + w > PANEL_W - 16 - (row = rows - 1 ? 100 : 0)) {
                if (row = rows - 1)
                    break
                row++, x := 16
                if (x + w > PANEL_W - 16 - (row = rows - 1 ? 100 : 0))
                    break
            }
            list.Push({name: item.name, x: x, row: row, w: w})
            x += w + 8
        }
        if (list.Length = P.folders.Length)
            break
    }
    if (row < rows - 1)   ; the last button always goes in the last row
        x := 16
    return {list: list, rows: rows, x: x, all: list.Length < P.folders.Length}
}

; Space the emoji takes in a button; more if the name is painted, because the emoji stays outside.
EmojiRoom(name) => StyleOf(name).emoji = "" ? 0 : StyleOf(name).color ? 32 : 22

DrawChip(name, x, y, w) {
    style := StyleOf(name), left := EmojiRoom(name)
    over := Zone(x, y, w, 32, FileIn.Bind(name), OpenStyle.Bind(name))
    Box(x, y, w, 32, 16, over ? C.hover : C.chip)
    if style.color
        Box(x + left, y, w - left, 32, 16, style.color & 0xFFFFFF | (over ? 0x8C000000 : 0x5E000000))
    if left
        DrawEmoji(style.emoji, x + 21, y + 16, 15)
    DrawText(name, x + 14 + left, y, w - 26 - left, 32, FONT, 13, C.text)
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
    if (P.mode = "done") {
        if withPhoto
            Zone(16, 16, 66, 44, (*) => ShowInFolder())
        if styles.Has(P.folder) {
            DrawTile(P.folder, left - 2, 24, 28)
            left += 34
        }
        DrawText(P.folder, left, 17, x - left, 22, FONT_BOLD, 14, C.text)
        DrawText(P.folder = Pinned() ? "Next ones go here too" : "Saved", left, 38, x - left, 20, FONT, 12, C.text2)
    }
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
    static canvas := 0   ; its own surface, to be able to measure before drawing
    if !canvas
        DllCall("gdiplus\GdipCreateFromHWND", "Ptr", 0, "Ptr*", &canvas)
    r := Buffer(16, 0), m := Buffer(16, 0)
    NumPut("Float", 0, "Float", 0, "Float", 4000, "Float", 100, r)
    DllCall("gdiplus\GdipMeasureString", "Ptr", canvas, "Str", text, "Int", -1, "Ptr", GetFont(family, size)
        , "Ptr", r, "Ptr", TextFormat(0), "Ptr", m, "Ptr", 0, "Ptr", 0)
    return Ceil(NumGet(m, 8, "Float"))
}

; Draws an emoji centered on a point. GDI+ only knows them in black and white, so Direct2D paints
; each one once and the picture is kept.
DrawEmoji(emoji, cx, cy, size) {
    static cache := Map()
    px := Round(size * SCALE), id := emoji "|" px, side := Round(px * 1.5)
    if !cache.Has(id)
        cache[id] := PaintEmoji(emoji, px, side)
    if !cache[id]
        return DrawText(emoji, cx - size, cy - size, size * 2, size * 2, "Segoe UI Emoji", size, C.text, 1)
    ; On whole pixels, so it stays sharp.
    x := Round(cx * SCALE - side / 2) / SCALE, y := Round(cy * SCALE - side / 2) / SCALE
    DllCall("gdiplus\GdipDrawImageRect", "Ptr", G, "Ptr", cache[id], "Float", x, "Float", y, "Float", side / SCALE, "Float", side / SCALE)
}

PaintEmoji(emoji, px, side) {
    static target := 0, writer := 0
    picture := 0, brush := 0, format := 0
    try {
        if !target {
            for dll in ["d2d1", "dwrite"]   ; stay loaded while their objects are in use
                DllCall("LoadLibrary", "Str", dll, "Ptr")
            id := Buffer(16), factory := 0, dw := 0, props := Buffer(28, 0), made := 0
            DllCall("ole32\CLSIDFromString", "Str", "{06152247-6F50-465A-9245-118BFD3B6007}", "Ptr", id)   ; ID2D1Factory
            DllCall("d2d1\D2D1CreateFactory", "UInt", 0, "Ptr", id, "Ptr", 0, "Ptr*", &factory, "HRESULT")
            DllCall("ole32\CLSIDFromString", "Str", "{B859EE5A-D838-4B5B-A2E8-1ADC7D93DB48}", "Ptr", id)   ; IDWriteFactory
            DllCall("dwrite\DWriteCreateFactory", "UInt", 0, "Ptr", id, "Ptr*", &dw, "HRESULT")
            NumPut("UInt", 1, "UInt", 87, "UInt", 1, "Float", 96, "Float", 96, props)   ; software, BGRA, premultiplied
            ComCall(16, factory, "Ptr", props, "Ptr*", &made)   ; CreateDCRenderTarget
            writer := dw, target := made
        }
        dc := DllCall("CreateCompatibleDC", "Ptr", 0, "Ptr"), bi := Buffer(40, 0), bits := 0
        NumPut("UInt", 40, "Int", side, "Int", -side, "UShort", 1, "UShort", 32, bi)
        bmp := DllCall("CreateDIBSection", "Ptr", dc, "Ptr", bi, "UInt", 0, "Ptr*", &bits, "Ptr", 0, "UInt", 0, "Ptr")
        previous := DllCall("SelectObject", "Ptr", dc, "Ptr", bmp, "Ptr")
        area := Buffer(16, 0), rect := Buffer(16, 0), color := Buffer(16)
        NumPut("Int", side, "Int", side, area, 8)
        NumPut("Float", side, "Float", side, rect, 8)
        NumPut("Float", 1, "Float", 1, "Float", 1, "Float", 1, color)
        ComCall(57, target, "Ptr", dc, "Ptr", area)   ; BindDC
        ComCall(15, writer, "Str", "Segoe UI Emoji", "Ptr", 0, "Int", 400, "Int", 0, "Int", 5, "Float", px, "Str", "", "Ptr*", &format)
        ComCall(3, format, "Int", 2)   ; centered
        ComCall(4, format, "Int", 2)
        ComCall(5, format, "Int", 1)   ; a single line
        ComCall(8, target, "Ptr", color, "Ptr", 0, "Ptr*", &brush)
        ComCall(34, target, "Int", 2, "Int")   ; gray smoothing: the background is transparent
        ComCall(48, target, "Int")   ; BeginDraw
        ComCall(47, target, "Ptr", 0, "Int")   ; Clear
        ComCall(27, target, "Str", emoji, "UInt", StrLen(emoji), "Ptr", format, "Ptr", rect, "Ptr", brush, "Int", 4, "Int", 0, "Int")
        ComCall(49, target, "Ptr", 0, "Ptr", 0)   ; EndDraw
        DllCall("GdiFlush")
        ; The picture uses the memory of bmp, which is never deleted: they are few and small.
        DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", side, "Int", side, "Int", side * 4, "Int", 0xE200B, "Ptr", bits, "Ptr*", &picture)
        DllCall("SelectObject", "Ptr", dc, "Ptr", previous)
        DllCall("DeleteDC", "Ptr", dc)
    }
    if brush
        ObjRelease(brush)
    if format
        ObjRelease(format)
    return picture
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
    ; Dark menu, like everything else.
    try {
        ux := DllCall("GetModuleHandle", "Str", "uxtheme", "Ptr") || DllCall("LoadLibrary", "Str", "uxtheme", "Ptr")
        DllCall(DllCall("GetProcAddress", "Ptr", ux, "Ptr", 135, "Ptr"), "Int", 2)
        DllCall(DllCall("GetProcAddress", "Ptr", ux, "Ptr", 136, "Ptr"))
    }
    UpdateTrayIcon()
    m := A_TrayMenu
    m.Delete()
    m.Add("Keep saving in a folder", ChoosePinned)
    m.Add("Open my screenshots", (*) => Run(SHOTS_DIR))
    m.Add("Customize folders", CustomizeFolders)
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
    m.Default := "Keep saving in a folder"
    m.ClickCount := 1   ; a single click on the icon opens it
}

; White folder on red; with a pinned folder, its emoji or its color, to know at a glance where screenshots go.
UpdateTrayIcon() {
    global G
    before := Critical("On")
    bmp := 0, hIcon := 0, name := Pinned(), style := StyleOf(name)
    DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", 32, "Int", 32, "Int", 0, "Int", 0x26200A, "Ptr", 0, "Ptr*", &bmp)
    DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", bmp, "Ptr*", &G)
    PrepareCanvas(1)
    if (style.emoji != "")
        DrawEmoji(style.emoji, 16, 16, 25)
    else {
        Box(1, 1, 30, 30, 8, style.color || C.brand)
        DrawIcon(name = "" ? 0xF12B : 0xE840, 0, 0, 32, 32, 18, 0xFFFFFFFF, 1)
    }
    DllCall("gdiplus\GdipDeleteGraphics", "Ptr", G)
    DllCall("gdiplus\GdipCreateHICONFromBitmap", "Ptr", bmp, "Ptr*", &hIcon)
    DllCall("gdiplus\GdipDisposeImage", "Ptr", bmp)
    if hIcon
        TraySetIcon("HICON:" hIcon)
    A_IconTip := name = "" ? "SnapDrawer " APP_VERSION : "SnapDrawer: saving in " name
    Critical(before)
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
    if HoldsScreenshot()
        FileAuto()
    DllCall("FindCloseChangeNotification", "Ptr", hChanges)
    DllCall("gdiplus\GdiplusShutdown", "UPtr", gdipToken)
}
