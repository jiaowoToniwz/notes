#Requires AutoHotkey v2.0

NOTES_DIR := A_ScriptDir  ; 数据目录（默认 = 脚本/exe 所在目录，可在设置窗口修改）
CFG_FILE := A_ScriptDir "\notes.ini"  ; 配置文件固定随程序：记录数据目录与热键
try {
    d := IniRead(CFG_FILE, "Settings", "dir", "")
    if d != "" {
        d := NormPath(d)
        ; dir 指向程序自身目录（多余残留）或已失效（目录被删/拷到别的机器）→ 清理并跟随程序，保证可移植性
        if d != A_ScriptDir && DirExist(d) {
            NOTES_DIR := d
        } else {
            IniDelete(CFG_FILE, "Settings", "dir")
        }
    }
}
catch {
}
NOTES_FILE := NOTES_DIR "\notes.md"
NOTE_HEADING := "## (\d{4}-\d{2}-\d{2} \d{2}:\d{2})"
A_FileEncoding := "UTF-8"

; 启动时确保目录和文件存在
DirCreate(NOTES_DIR)
EnsureNotesFile()

; 托盘菜单
A_TrayMenu.Delete()
A_TrayMenu.Add("笔记列表", (*) => MainList())
A_TrayMenu.Add("打开笔记", (*) => Run(NOTES_FILE))
A_TrayMenu.Add("打开目录", (*) => Run(NOTES_DIR))
A_TrayMenu.Add("设置", (*) => SettingsWindow())
A_TrayMenu.Add()
A_TrayMenu.Add("退出", (*) => ExitApp())
A_TrayMenu.Default := "笔记列表"  ; 双击托盘图标打开笔记列表

; ================= 全局热键配置（启动时注册，可在设置窗口修改） =================
DEF_KEYS := ["^!n", "^!m", "^!c"]  ; 默认键：快速笔记 / 笔记列表 / 收藏文字
cfgQuick := ""  ; 快速笔记
cfgMain := ""   ; 笔记列表
cfgCopy := ""   ; 收藏文字

ReadIniKey(key, def) {
    global CFG_FILE
    try {
        return IniRead(CFG_FILE, "Hotkeys", key, def)
    }
    catch {
        return def
    }
}

TryRegHotkey(cfg, def, cb) {
    try {
        Hotkey(cfg, cb)
        return cfg
    }
    catch {
    }
    try {
        Hotkey(def, cb)  ; 配置键被占用时退回默认键
        return def
    }
    catch {
        return ""
    }
}

InitHotkeys() {
    global cfgQuick, cfgMain, cfgCopy, DEF_KEYS
    cfgQuick := ReadIniKey("quick", DEF_KEYS[1])
    cfgMain := ReadIniKey("main", DEF_KEYS[2])
    cfgCopy := ReadIniKey("copy", DEF_KEYS[3])
    cfgQuick := TryRegHotkey(cfgQuick, DEF_KEYS[1], (*) => QuickNote())
    cfgMain := TryRegHotkey(cfgMain, DEF_KEYS[2], (*) => MainList())
    cfgCopy := TryRegHotkey(cfgCopy, DEF_KEYS[3], (*) => CopySelection())
}
InitHotkeys()

; ================= 设置窗口（热键 + 笔记路径） =================
SettingsWin := ""
SettingsEdits := []
SettingsPathEdit := ""
SettingsOrig := []
SettingsCbs := [(*) => QuickNote(), (*) => MainList(), (*) => CopySelection()]
OnMessage(0x100, SettingsKeyMsg)  ; 拦截按键用于录入快捷键

SettingsWindow() {
    global SettingsWin, SettingsEdits, SettingsPathEdit, SettingsOrig, cfgQuick, cfgMain, cfgCopy, NOTES_DIR
    vals := [cfgQuick, cfgMain, cfgCopy]
    SettingsOrig := vals
    for k in SettingsOrig
        try Hotkey(k, , "Off")  ; 打开/重开期间禁用热键，防止录入时误触发
    if SettingsWin {
        for i, ed in SettingsEdits
            ed.Value := ToFriendly(vals[i])
        SettingsPathEdit.Value := NOTES_DIR
        SettingsWin.Show()
        return
    }
    SettingsWin := Gui("+AlwaysOnTop", "设置")
    SettingsWin.MarginX := 14
    SettingsWin.MarginY := 14
    SettingsWin.SetFont("s10", "Segoe UI")
    names := ["快速笔记", "笔记列表", "收藏文字"]
    ys := [14, 52, 90]
    for i, name in names {
        SettingsWin.Add("Text", "x14 y" (ys[i] + 3) " w80", name "：")
        ed := SettingsWin.Add("Edit", "x102 y" ys[i] " w180 h24 ReadOnly", ToFriendly(vals[i]))
        SettingsEdits.Push(ed)
    }
    SettingsWin.Add("Text", "x14 y128 w400 c666666", "点击输入框后直接按组合键（须含 Ctrl/Alt/Shift）")
    SettingsWin.Add("Text", "x14 y179 w80", "笔记路径：")
    SettingsPathEdit := SettingsWin.Add("Edit", "x102 y176 w180 h24", NOTES_DIR)
    SettingsWin.Add("Button", "x290 y176 w64 h24", "浏览…").OnEvent("Click", SettingsBrowseDir)
    SettingsWin.Add("Text", "x14 y214 w320 c666666", "笔记（notes.md）存放目录，保存后立即生效")
    SettingsWin.Add("Button", "x14 y262 w80 h24", "恢复默认").OnEvent("Click", SettingsReset)
    SettingsWin.Add("Button", "x102 y262 w80 h24", "保存").OnEvent("Click", SettingsSave)
    SettingsWin.Add("Button", "x190 y262 w80 h24", "取消").OnEvent("Click", SettingsCancel)
    SettingsWin.OnEvent("Close", SettingsCancel)
    SettingsWin.OnEvent("Escape", SettingsCancel)
    SettingsWin.Show()
}

SettingsBrowseDir(*) {
    global SettingsWin, SettingsPathEdit
    ; 弹窗前临时取消置顶，否则系统对话框会被置顶的设置窗口盖住（AlwaysOnTop 遮挡铁律）
    WinSetAlwaysOnTop(0, "ahk_id " SettingsWin.Hwnd)
    sel := ""
    try {
        ; IFileDialog：完整目录树 + 默认定位到当前笔记路径（DirSelect/SHBrowseForFolder 的起始目录会被当树根，无法两者兼得）
        fd := ComObject("{DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7}", "{42f85136-db7e-439c-85f1-e4075d135fc8}")
        ComCall(9, fd, "UInt", 0x20 | 0x40)          ; SetOptions: FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM
        ComCall(17, fd, "Str", "选择笔记存放目录")     ; SetTitle
        if SettingsPathEdit.Value != "" {
            item := 0
            ; alpha 版 DllCall 无 "GUID" 类型，手工构造 IShellItem 的 IID（43826d1e-e718-42ee-bc55-a1e261c37bfe）
            iid := Buffer(16)
            NumPut("UInt", 0x43826d1e, iid, 0)
            NumPut("UShort", 0xe718, iid, 4)
            NumPut("UShort", 0x42ee, iid, 6)
            NumPut("UChar", 0xbc, iid, 8)
            NumPut("UChar", 0x55, iid, 9)
            NumPut("UChar", 0xa1, iid, 10)
            NumPut("UChar", 0xe2, iid, 11)
            NumPut("UChar", 0x61, iid, 12)
            NumPut("UChar", 0xc3, iid, 13)
            NumPut("UChar", 0x7b, iid, 14)
            NumPut("UChar", 0xfe, iid, 15)
            hr := DllCall("shell32\SHCreateItemFromParsingName", "Str", SettingsPathEdit.Value, "Ptr", 0, "Ptr", iid, "Ptr*", &item)
            if hr = 0 && item {
                ComCall(12, fd, "Ptr", item)         ; SetFolder 定位到当前路径（不锁死导航）
                ObjRelease(item)
            }
        }
        if ComCall(3, fd, "Ptr", SettingsWin.Hwnd) = 0 {   ; Show
            result := 0
            if ComCall(20, fd, "Ptr*", &result) = 0 && result {  ; GetResult
                psz := 0
                if ComCall(5, result, "Int", 0x80058000, "Ptr*", &psz) = 0 && psz {  ; GetDisplayName(SIGDN_FILESYSPATH)
                    sel := StrGet(psz, "UTF-16")
                    DllCall("ole32\CoTaskMemFree", "Ptr", psz)
                }
                ObjRelease(result)
            }
        }
    } catch {
        sel := DirSelect("", 3, "选择笔记存放目录")  ; 兼容回退：完整目录树（不定位）
    }
    WinSetAlwaysOnTop(1, "ahk_id " SettingsWin.Hwnd)
    if sel != "" {
        SettingsPathEdit.Value := sel
    }
}

SettingsKeyMsg(wParam, lParam, msg, hwnd) {
    global SettingsWin, SettingsEdits
    if !SettingsWin || !WinActive("ahk_id " SettingsWin.Hwnd)
        return
    if wParam = 0x1B {  ; Esc 清空当前输入框
        fc := SettingsWin.FocusedCtrl
        if fc && HasVal(SettingsEdits, fc) {
            fc.Value := ""
            return 1
        }
        return
    }
    fc := SettingsWin.FocusedCtrl
    if !fc || !HasVal(SettingsEdits, fc)
        return
    keyName := KeyNameForVK(wParam)
    if keyName = ""
        return
    if GetKeyState("LWin") || GetKeyState("RWin") {
        TrayTip("不支持 Win 键", "设置", 2)
        return 1
    }
    mods := ""
    if GetKeyState("Ctrl") {
        mods .= "^"
    }
    if GetKeyState("Alt") {
        mods .= "!"
    }
    if GetKeyState("Shift") {
        mods .= "+"
    }
    if mods = "" && !RegExMatch(keyName, "^F\d+$") {
        TrayTip("快捷键需含 Ctrl/Alt/Shift 之一", "设置", 2)
        return 1
    }
    fc.Value := ToFriendly(mods keyName)
    return 1
}

KeyNameForVK(wParam) {
    if wParam >= 0x30 && wParam <= 0x39 || wParam >= 0x41 && wParam <= 0x5A {
        return Chr(wParam)
    }
    if wParam >= 0x60 && wParam <= 0x69 {
        n := wParam - 0x60
        return "Numpad" n
    }
    if wParam >= 0x70 && wParam <= 0x87 {
        n := wParam - 0x70 + 1
        return "F" n
    }
    if wParam = 0x6A {
        return "NumpadMult"
    }
    if wParam = 0x6B {
        return "NumpadAdd"
    }
    if wParam = 0x6D {
        return "NumpadSub"
    }
    if wParam = 0x6E {
        return "NumpadDot"  ; 小数点（NumpadDec 不是有效键名）
    }
    if wParam = 0x6F {
        return "NumpadDiv"
    }
    return ""
}

SettingsReset(*) {
    global SettingsEdits, SettingsPathEdit, DEF_KEYS
    for i, ed in SettingsEdits
        ed.Value := ToFriendly(DEF_KEYS[i])
    SettingsPathEdit.Value := A_ScriptDir
}

SettingsSave(*) {
    global SettingsEdits, SettingsPathEdit, SettingsWin, SettingsOrig, SettingsCbs, cfgQuick, cfgMain, cfgCopy, NOTES_DIR, NOTES_FILE
    newKeys := [FromFriendly(SettingsEdits[1].Value), FromFriendly(SettingsEdits[2].Value), FromFriendly(SettingsEdits[3].Value)]
    for i, k in newKeys {
        if k = "" {
            MsgBox("请为每项都设置快捷键", "设置", "T3 0x40000")
            return
        }
    }
    if newKeys[1] = newKeys[2] || newKeys[1] = newKeys[3] || newKeys[2] = newKeys[3] {
        MsgBox("三个快捷键不能相同", "设置", "T3 0x40000")
        return
    }
    newDir := NormPath(SettingsPathEdit.Value)
    if newDir = "" {
        MsgBox("请设置笔记存放路径", "设置", "T3 0x40000")
        return
    }
    if !RegExMatch(newDir, "^[A-Za-z]:") && !RegExMatch(newDir, "^\\\\") {
        MsgBox("笔记路径需为绝对路径，如 D:\MyNotes", "设置", "T3 0x40000")
        return
    }
    moved := newDir != NOTES_DIR
    if moved {
        try {
            DirCreate(newDir)
        }
        catch {
            MsgBox("无法创建目录：" newDir, "设置", "T3 0x40000")
            return
        }
        ; 迁移旧笔记放在热键注册之前：此后任何失败都不会留下"笔记消失"的中间状态
        oldFile := NOTES_FILE
        newFile := newDir "\notes.md"
        if FileExist(oldFile) && !FileExist(newFile) {
            if MsgBox("是否将现有笔记复制到新位置？`n" oldFile "`n→ " newFile, "笔记迁移", "YesNo 0x40000") = "Yes" {
                try {
                    FileCopy(oldFile, newFile)
                }
                catch {
                    MsgBox("复制笔记失败，已取消修改：`n" oldFile, "笔记迁移", "T3 0x40000")
                    return
                }
            }
        }
    }
    ; 先禁用全部旧键（交换键位场景必须按此顺序），再逐个注册新键
    for k in SettingsOrig
        try Hotkey(k, , "Off")
    for i, k in newKeys {
        try Hotkey(k, SettingsCbs[i], "On")  ; "On"：旧键被禁用过，注册时需重新启用
        catch {
            ; 回滚：清理已注册的新键，恢复全部旧键（含键位交换时按位置对应回调）
            for j, nk in newKeys
                if j <= i && !HasVal(SettingsOrig, nk)
                    try Hotkey(nk, , "Off")
            for j, ok in SettingsOrig
                try Hotkey(ok, SettingsCbs[j], "On")
            MsgBox("快捷键无效或已被占用：" SettingsEdits[i].Value, "设置", "T3 0x40000")
            return
        }
    }
    if moved {
        NOTES_DIR := newDir
        NOTES_FILE := newFile
        EnsureNotesFile()
        RefreshList()  ; 列表窗口按新路径刷新
    }
    try {
        IniWrite(newKeys[1], CFG_FILE, "Hotkeys", "quick")
        IniWrite(newKeys[2], CFG_FILE, "Hotkeys", "main")
        IniWrite(newKeys[3], CFG_FILE, "Hotkeys", "copy")
        ; 只有自定义路径（非程序目录）才记录；等于程序目录时删除，保持"跟随 exe"的可移植性
        if NOTES_DIR != A_ScriptDir
            IniWrite(NOTES_DIR, CFG_FILE, "Settings", "dir")
        else
            IniDelete(CFG_FILE, "Settings", "dir")
    }
    catch {
        TrayTip("配置写入失败（目录可能只读），本次设置重启后不保留", "设置", 3)
    }
    cfgQuick := newKeys[1]
    cfgMain := newKeys[2]
    cfgCopy := newKeys[3]
    SettingsWin.Hide()
}

SettingsCancel(*) {
    global SettingsWin, SettingsOrig, SettingsCbs
    for i, ok in SettingsOrig
        try Hotkey(ok, SettingsCbs[i], "On")  ; 重新启用旧键
    SettingsWin.Hide()
}

ToFriendly(hk) {
    out := ""
    if InStr(hk, "^") {
        out .= "Ctrl+"
    }
    if InStr(hk, "!") {
        out .= "Alt+"
    }
    if InStr(hk, "+") {
        out .= "Shift+"
    }
    if InStr(hk, "#") {
        out .= "Win+"
    }
    key := StrReplace(hk, "^", "")
    key := StrReplace(key, "!", "")
    key := StrReplace(key, "+", "")
    key := StrReplace(key, "#", "")
    if StrLen(key) = 1 && RegExMatch(key, "i)^[a-z]$")
        key := StrUpper(key)
    return out key
}

FromFriendly(s) {
    out := ""
    if RegExMatch(s, "i)Ctrl") {
        out .= "^"
    }
    if RegExMatch(s, "i)Alt") {
        out .= "!"
    }
    if RegExMatch(s, "i)Shift") {
        out .= "+"
    }
    if RegExMatch(s, "i)Win") {
        out .= "#"
    }
    key := RegExReplace(s, "i)^.*\+(.+)$", "$1")
    return out key
}

HasVal(arr, v) {
    for x in arr
        if x = v
            return true
    return false
}

NormPath(p) {
    p := Trim(p)
    p := StrReplace(p, "/", "\")
    p := RegExReplace(p, "\\+$", "")
    if p != "" && RegExMatch(p, "^[A-Za-z]:$") {
        p .= "\"  ; 保留盘符根（D:\），避免变成相对路径 D:
    }
    return p
}

EnsureNotesFile() {
    global NOTES_FILE
    if !FileExist(NOTES_FILE) {
        FileAppend("# 快速笔记`n", NOTES_FILE, "UTF-8")
    }
}

; ================= 新增便签窗口（类 Windows 便签样式） =================
NotesWin := ""
NotesEdit := ""

QuickNote() {
    global NotesWin, NotesEdit, NotesBtnSave, NotesBtnCancel
    if NotesWin {
        NotesWin.Show()
        NotesEdit.Focus()
        return
    }
    NotesWin := Gui("+AlwaysOnTop +Resize +MinSize420x300", "快速笔记")
    NotesWin.BackColor := "FFFFE1"
    NotesWin.MarginX := 14
    NotesWin.MarginY := 14
    NotesWin.SetFont("s12", "Segoe UI")
    NotesEdit := NotesWin.Add("Edit", "w420 h220 Multi Wrap -Border BackgroundFFFFE1")
    NotesWin.SetFont("s9", "Segoe UI")
    NotesBtnSave := NotesWin.Add("Button", "Default w90", "保存")
    NotesBtnSave.OnEvent("Click", QuickSave)
    NotesBtnCancel := NotesWin.Add("Button", "w90 x+8", "取消")
    NotesBtnCancel.OnEvent("Click", QuickCancel)
    NotesWin.OnEvent("Close", QuickCancel)
    NotesWin.OnEvent("Escape", QuickCancel)
    NotesWin.OnEvent("Size", QuickNoteSize)
    NotesWin.Show()
    NotesEdit.Focus()
}

QuickNoteSize(GuiObj, MinMax, Width, Height) {
    global NotesEdit, NotesBtnSave, NotesBtnCancel
    if MinMax = -1
        return
    ew := Width - 28
    eh := Height - 14 - 14 - 34 - 14
    if eh < 100
        return
    NotesEdit.Move(14, 14, ew, eh)
    by := 14 + eh + 14
    NotesBtnSave.Move(14, by)
    NotesBtnCancel.Move(14 + 98, by)
}

#HotIf WinActive("快速笔记")
^Enter::QuickSave()
#HotIf

QuickSave(*) {
    global NotesWin, NotesEdit
    text := Trim(NotesEdit.Value)
    if text != "" {
        AppendNote(text)
        NotesEdit.Value := ""
    }
    NotesWin.Hide()
    RefreshList()
}

QuickCancel(*) {
    global NotesWin, NotesEdit
    NotesEdit.Value := ""
    NotesWin.Hide()
}

; ================= 笔记列表主页面 =================
MainWin := ""
MainLV := ""
MainSearch := ""
MainEmpty := ""
MainMap := Map()
OnMessage(0x100, MainListKeyMsg)

MainList() {
    global MainWin, MainLV, MainSearch, MainEmpty
    if MainWin {
        MainWin.Show()
        RefreshList()
        MainSearch.Focus()
        return
    }
    MainWin := Gui("+AlwaysOnTop", "笔记列表")
    MainWin.MarginX := 12
    MainWin.MarginY := 12
    MainWin.SetFont("s10", "Segoe UI")
    MainWin.Add("Text", "w50", "搜索：")
    MainSearch := MainWin.Add("Edit", "x+8 w480 h24", "")
    MainSearch.OnEvent("Change", (*) => RefreshList())
    MainLV := MainWin.Add("ListView", "w560 h320 +Grid +LV0x10000", ["时间", "内容"])
    MainLV.OnEvent("DoubleClick", (lv, row) => ViewNote(row))
    MainWin.Add("Button", "x70 y380 w80", "新增").OnEvent("Click", (*) => QuickNote())
    MainWin.Add("Button", "x158 y380 w80", "查看").OnEvent("Click", (*) => ViewSelected())
    MainWin.Add("Button", "x246 y380 w80", "复制").OnEvent("Click", CopySelectedNote)
    MainWin.Add("Button", "x334 y380 w80", "删除").OnEvent("Click", (*) => DeleteSelected())
    MainWin.Add("Button", "x422 y380 w80", "刷新").OnEvent("Click", (*) => RefreshList())
    MainWin.Add("Button", "x510 y380 w80", "关闭").OnEvent("Click", (*) => MainWin.Hide())
    MainEmpty := MainWin.Add("Text", "x558 y16 w72 h18 c595959 Hidden")
    MainWin.OnEvent("Close", (*) => MainWin.Hide())
    MainWin.OnEvent("Escape", (*) => MainWin.Hide())
    MainWin.Show()
    RefreshList()
    MainSearch.Focus()
}

RefreshList() {
    global MainLV, MainSearch, MainEmpty, MainMap, NOTES_FILE
    if !MainLV
        return
    wasCritical := A_IsCritical
    Critical("On")
    try {
        path := NOTES_FILE
        try content := FileExist(path) ? FileRead(path, "UTF-8") : ""
        catch OSError
            return
        snapshot := {path: path, text: content}
        query := Trim(MainSearch.Value)
        selected := NoteAtRow(MainLV.GetNext(0))
        MainMap := Map()
        MainLV.Delete()
        for entry in ParseNotes(content) {
            match := query = "" ? 0 : InStr(entry.body, query)
            if query != "" && !match && !InStr(entry.time, query)
                continue
            row := MainLV.Add("", entry.time, PreviewText(entry.body, match, StrLen(query)))
            MainMap[ListItemId(row)] := {snapshot: snapshot, entry: entry}
        }
        MainLV.ModifyCol(1, 120)
        MainLV.ModifyCol(2, 430)
        MainEmpty.Text := query = "" ? "暂无笔记" : "无匹配笔记"
        MainEmpty.Visible := MainLV.GetCount() = 0
        if row := FindResultRow(selected)
            SelectResult(row)
    } finally {
        Critical(wasCritical)
    }
}

MainListKeyMsg(key, lParam, msg, hwnd) {
    global MainSearch, MainLV
    if !MainLV || (key != 0x28 && key != 0x0D && key != 0x43)
        return
    if GetKeyState("Alt") || GetKeyState("Shift") || GetKeyState("LWin") || GetKeyState("RWin")
        return
    if GetKeyState("Ctrl") {
        if key = 0x43 && hwnd = MainLV.Hwnd {
            if !(lParam & 0x40000000)
                CopySelectedNote()
            return 0
        }
        return
    }
    if key = 0x28 && hwnd = MainSearch.Hwnd && MainLV.GetCount() && !SearchIsComposing(hwnd) {
        row := MainLV.GetNext(0)
        SelectResult(row ? row : 1)
        MainLV.Focus()
        return 0
    }
    if key = 0x0D && hwnd = MainLV.Hwnd {
        if !(lParam & 0x40000000) && (row := MainLV.GetNext(0))
            ViewNote(row)
        return 0
    }
}

SearchIsComposing(hwnd) {
    context := DllCall("imm32\ImmGetContext", "Ptr", hwnd, "Ptr")
    if !context
        return false
    try return DllCall("imm32\ImmGetCompositionStringW", "Ptr", context, "UInt", 0x8,
        "Ptr", 0, "UInt", 0, "Int") > 0
    finally DllCall("imm32\ImmReleaseContext", "Ptr", hwnd, "Ptr", context)
}

ListItemId(row) {
    global MainLV
    ; LVM_MAPINDEXTOID 的标识跟随列表项，点击列标题排序后不随行号变化。
    return DllCall("SendMessageW", "Ptr", MainLV.Hwnd, "UInt", 0x10B4,
        "UPtr", row - 1, "Ptr", 0, "UInt")
}

NoteAtRow(row) {
    global MainLV, MainMap
    if row < 1 || row > MainLV.GetCount()
        return 0
    id := ListItemId(row)
    return id = 0xFFFFFFFF ? 0 : MainMap.Get(id, 0)
}

FindResultRow(target, body := unset) {
    global MainLV, MainMap
    if !target
        return 0
    expected := IsSet(body) ? body : target.entry.body
    prefixLength := target.entry.bodyStart - 1
    for id, result in MainMap {
        if result.entry.start != target.entry.start || !(result.entry.body == expected)
            continue
        ; 刷新后只恢复能确认仍在同一文件位置的笔记。
        if result.snapshot != target.snapshot && (result.snapshot.path != target.snapshot.path
            || !(SubStr(result.snapshot.text, 1, prefixLength) == SubStr(target.snapshot.text, 1, prefixLength)))
            return 0
        ; LVM_MAPIDTOINDEX 返回排序后当前的零基行号。
        return DllCall("SendMessageW", "Ptr", MainLV.Hwnd, "UInt", 0x10B5,
            "UPtr", id, "Ptr", 0, "Int") + 1
    }
    return 0
}

SelectResult(row) {
    global MainLV
    MainLV.Modify(0, "-Select")
    MainLV.Modify(row, "Select Focus Vis")
}

ViewSelected() {
    global MainLV
    row := MainLV.GetNext(0)
    if row = 0 {
        MsgBox("请先选择一条笔记", "提示", "T3 0x40000")
        return
    }
    ViewNote(row)
}

CopySelectedNote(*) {
    global MainLV
    target := NoteAtRow(MainLV.GetNext(0))
    if !target {
        TrayTip("请先选择一条笔记", "复制笔记")
        return
    }
    body := target.entry.body
    if body = "" {
        TrayTip("这条笔记没有正文", "复制笔记")
        return
    }
    try A_Clipboard := StrReplace(body, "`n", "`r`n")
    catch Error {
        TrayTip("暂时无法写入剪贴板，请重试", "复制笔记")
        return
    }
    TrayTip("已复制笔记正文", "复制笔记")
}

ViewNote(row) {
    if target := NoteAtRow(row) {
        SelectResult(row)
        ShowDetail(target)
    }
}

; ================= 笔记详情（查看 / 编辑 / 删除） =================
DetailWin := ""
DetailEdit := ""
DetailTarget := 0

ShowDetail(target) {
    global DetailWin, DetailEdit, DetailTarget, DetailTimeText, DetailBtnSave, DetailBtnDelete, DetailBtnClose
    DetailTarget := target
    entry := target.entry
    if DetailWin {
        DetailTimeText.Text := "时间：" entry.time
        DetailEdit.Value := entry.body
        DetailWin.Show()
        DetailEdit.Focus()
        return
    }
    DetailWin := Gui("+AlwaysOnTop +Resize +MinSize460x340", "笔记详情")
    DetailWin.BackColor := "FFFFE1"
    DetailWin.MarginX := 14
    DetailWin.MarginY := 14
    DetailWin.SetFont("s11", "Segoe UI")
    DetailTimeText := DetailWin.Add("Text", "w440 c444444", "时间：" entry.time)
    DetailEdit := DetailWin.Add("Edit", "w440 h240 Multi Wrap -Border BackgroundFFFFE1", entry.body)
    DetailWin.SetFont("s9", "Segoe UI")
    DetailBtnSave := DetailWin.Add("Button", "Default w90", "保存修改")
    DetailBtnSave.OnEvent("Click", SaveDetail)
    DetailBtnDelete := DetailWin.Add("Button", "w90 x+8", "删除")
    DetailBtnDelete.OnEvent("Click", DeleteDetail)
    DetailBtnClose := DetailWin.Add("Button", "w90 x+8", "关闭")
    DetailBtnClose.OnEvent("Click", CloseDetail)
    DetailWin.OnEvent("Close", CloseDetail)
    DetailWin.OnEvent("Escape", (*) => SetTimer(CloseDetail, -1))
    DetailWin.OnEvent("Size", DetailSize)
    DetailWin.Show()
    DetailEdit.Focus()
}

CloseDetail(*) {
    global DetailTarget
    ReturnToList(FindResultRow(DetailTarget))
}

ReturnToList(row) {
    global DetailWin, MainWin, MainLV, MainSearch
    MainWin.Show()
    DetailWin.Hide()
    DllCall("SetActiveWindow", "Ptr", MainWin.Hwnd, "Ptr")
    if row {
        SelectResult(row)
        MainLV.Focus()
    } else {
        MainSearch.Focus()
    }
}

DetailSize(GuiObj, MinMax, Width, Height) {
    global DetailTimeText, DetailEdit, DetailBtnSave, DetailBtnDelete, DetailBtnClose
    if MinMax = -1
        return
    ew := Width - 28
    eh := Height - 14 - 22 - 14 - 34 - 14
    if eh < 100
        return
    DetailTimeText.Move(14, 14, ew, 22)
    DetailEdit.Move(14, 50, ew, eh)
    by := 50 + eh + 14
    DetailBtnSave.Move(14, by)
    DetailBtnDelete.Move(112, by)
    DetailBtnClose.Move(210, by)
}

SaveDetail(*) {
    global DetailEdit, DetailTarget
    text := RTrim(DetailEdit.Value, "`r`n `t")
    if text = "" {
        MsgBox("笔记内容不能为空", "提示", "T3 0x40000")
        return
    }
    target := DetailTarget
    if TryChangeNote(target, text) && DetailTarget == target
        ReturnToList(FindResultRow(target, StrReplace(text, "`r`n", "`n")))
}

DeleteSelected() {
    global MainLV
    target := NoteAtRow(MainLV.GetNext(0))
    if !target {
        MsgBox("请先选择一条笔记", "提示", "T3 0x40000")
        return
    }
    if MsgBox("确定删除这条笔记？", "删除笔记", "OKCancel 0x40000") = "OK"
        TryChangeNote(target)
}

DeleteDetail(*) {
    global DetailTarget
    target := DetailTarget
    if MsgBox("确定删除这条笔记？", "删除笔记", "OKCancel 0x40000") = "OK"
        && TryChangeNote(target) && DetailTarget == target
        ReturnToList(0)
}

TryChangeNote(target, replacement := "") {
    try {
        wasCritical := A_IsCritical
        Critical("On")
        try UpdateNote(target, replacement)
        finally Critical(wasCritical)
    } catch as err {
        MsgBox(err.Message, "无法更新笔记", "0x40000")
        return false
    }
    RefreshList()
    return true
}

; ================= 数据读写 =================
ParseNotes(text) {
    global NOTE_HEADING
    entries := []
    entry := 0
    bodyLines := []
    pos := 1
    limit := StrLen(text) + 1
    for rawLine in StrSplit(text, "`n") {
        line := Trim(rawLine, "`r")
        nextPos := Min(pos + StrLen(rawLine) + 1, limit)
        if RegExMatch(line, "^" NOTE_HEADING "$", &m) {
            if entry {
                entry.end := pos
                entry.body := JoinLines(bodyLines)
            }
            entry := {time: m[1], start: pos, bodyStart: nextPos, end: limit}
            entries.Push(entry)
            bodyLines := []
        } else if entry {
            bodyLines.Push(line)
        }
        pos := nextPos
    }
    if entry
        entry.body := JoinLines(bodyLines)
    return entries
}

JoinLines(lines) {
    while lines.Length > 0 && Trim(lines[lines.Length], " `t") = "" {
        lines.Pop()
    }
    out := ""
    for i, line in lines {
        if i > 1
            out .= "`n"
        out .= line
    }
    return out
}

UpdateNote(target, replacement) {
    global NOTES_FILE, NOTE_HEADING
    snapshot := target.snapshot
    path := snapshot.path
    if path != NOTES_FILE
        throw Error("笔记目录已变更。请从列表重新打开要操作的笔记。")
    ; OPEN_EXISTING。持有写访问权并拒绝其他写入，允许原子替换所需的删除访问。
    guard := DllCall("CreateFileW", "Str", path, "UInt", 0xC0000000, "UInt", 5,
        "Ptr", 0, "UInt", 3, "UInt", 0, "Ptr", 0, "Ptr")
    if guard = -1
        throw Error("无法打开笔记文件进行更新。请确认文件仍存在且未被其他程序占用。")
    try {
        reader := FileOpen(path, "r", "UTF-8")
        try {
            encoding := reader.Pos = 0 ? "UTF-8-RAW" : reader.Encoding
            current := reader.Read()
        } finally {
            reader.Close()
        }
        original := snapshot.text
        boundary := StrLen(original) + 1
        appended := SubStr(current, boundary)
        ; 只有在旧内容完整保留且尾部从新笔记标题开始时，才能安全沿用旧位置。
        appendOnly := (SubStr(original, -1) = "`n" || RegExMatch(appended, "^\r?\n"))
            && RegExMatch(appended, "^(?:\r?\n)*" NOTE_HEADING "(?:\r?\n|$)")
        if !(SubStr(current, 1, boundary - 1) == original) || (appended != "" && !appendOnly)
            throw Error("笔记文件已有其他修改，本次未写入。请刷新列表后重新打开笔记。")

        entry := target.entry
        head := SubStr(current, 1, (replacement = "" ? entry.start : entry.bodyStart) - 1)
        if replacement != "" {
            heading := SubStr(current, entry.start, entry.bodyStart - entry.start)
            eol := SubStr(heading, -2) = "`r`n" ? "`r`n" : "`n"
            if SubStr(heading, -1) != "`n"
                head .= eol
            head .= StrReplace(StrReplace(replacement, "`r`n", "`n"), "`n", eol) . eol
            if entry.end < boundary
                head .= eol
        }
        WriteNotes(path, current, head . SubStr(current, entry.end), encoding)
    } finally {
        DllCall("CloseHandle", "Ptr", guard)
    }
}

WriteNotes(path, previous, content, encoding) {
    SplitPath(path, , &dir)
    tempName := Buffer(520, 0)
    if !DllCall("GetTempFileNameW", "Str", dir, "Str", "nts", "UInt", 0, "Ptr", tempName, "UInt")
        throw Error("无法在笔记目录创建临时文件。")
    temp := StrGet(tempName, "UTF-16")
    backup := temp ".bak"
    preserveTemp := false
    try {
        file := FileOpen(temp, "w", encoding)
        try file.Write(content)
        finally file.Close()
        if !(FileRead(temp, "UTF-8") == content)
            throw Error("临时文件校验失败。")
        if !(FileRead(path, "UTF-8") == previous)
            throw Error("笔记文件已有其他修改，本次未写入。请刷新列表后重新打开笔记。")
        if !ReplaceNotesFile(path, temp, backup) {
            if FileExist(backup) && !FileExist(path)
                try FileMove(backup, path)
            suffix := FileExist(backup) ? "`n原文件保留在 " backup : ""
            throw Error("未能替换笔记文件，请检查文件权限后重试。" suffix)
        }
        ; 外部编辑器也可能通过重命名换入文件。核对实际被换下的版本，保留冲突数据。
        try unchanged := FileRead(backup, "UTF-8") == previous
        catch OSError
            throw Error("无法校验替换前的文件，原文件保留在 " backup)
        if !unchanged {
            if FileRead(path, "UTF-8") == content && ReplaceNotesFile(path, backup, temp) {
                preserveTemp := true
                try restored := FileRead(temp, "UTF-8") == content
                catch OSError
                    restored := false
                if !restored
                    throw Error("检测到同时更新，两个版本分别保留在笔记文件和 " temp)
                preserveTemp := false
                throw Error("检测到外部修改，已保留外部版本。请刷新列表后重新打开笔记。")
            }
            throw Error("检测到同时更新，外部版本保留在 " backup)
        }
        try FileDelete(backup)
    } finally {
        if !preserveTemp
            try FileDelete(temp)
    }
}

ReplaceNotesFile(path, replacement, backup) {
    return DllCall("ReplaceFileW", "Str", path, "Str", replacement, "Str", backup,
        "UInt", 0, "Ptr", 0, "Ptr", 0, "Int")
}

PreviewText(body, match := 0, matchLength := 0) {
    if match {
        start := Max(1, match - Max(0, Min(14, 50 - matchLength)))
        excerpt := SubStr(body, start, Max(50, matchLength))
        preview := Trim(StrReplace(StrReplace(excerpt, "`n", " "), "`t", " "))
        return (start > 1 ? "…" : "") . preview
            . (start + StrLen(excerpt) <= StrLen(body) ? "…" : "")
    }
    lines := StrSplit(body, "`n")
    for line in lines {
        line := Trim(line)
        if line != "" {
            if StrLen(line) > 50
                return SubStr(line, 1, 50) "…"
            return line
        }
    }
    return "(空)"
}

; ================= 收藏选中文字（经剪贴板） =================
CopySelection(*) {
    clipSaved := ClipboardAll()
    A_Clipboard := ""
    Send("^c")
    if !ClipWait(1) {
        A_Clipboard := clipSaved
        return
    }
    sel := Trim(A_Clipboard)
    A_Clipboard := clipSaved
    if sel = ""
        return
    winTitle := WinGetTitle("A")
    AppendNote("> " sel "`n`n— 来自：" winTitle)
    RefreshList()
}

AppendNote(text) {
    global NOTES_FILE
    stamp := FormatTime(, "yyyy-MM-dd HH:mm")
    FileAppend("`n## " stamp "`n" text "`n", NOTES_FILE, "UTF-8")
    TrayTip(text, "已保存", 2)
}
