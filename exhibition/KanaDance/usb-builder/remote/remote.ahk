#Requires AutoHotkey v2.0
#SingleInstance Force
#UseHook

; ============================================================
;  remote.ahk — 展示のリモコン（ELECOM P-SRB01BK）を KanaDance のシャッターにする
;  リモコンは押すたびに音量キーの Up と Down を交互に送る。どちらも F13 に変えて送り、
;  KanaDance は F13 でシャッターを切る。音量そのものは変わらないように元のキーは止める。
;  実行中は PC のキーボードの音量キーも F13 になる（リモコンだけを見分けてはいない）。
;
;  「KanaDance を起動.bat」が起動する。KanaDance のサーバ（server.py）が終わると、
;  これも自分で終わって音量キーが元に戻る。手で止めるときは Ctrl+Alt+Q。
; ============================================================

A_IconTip := "KanaDance リモコン（音量キー → シャッター）。Ctrl+Alt+Q で終了"

; 押すたびに F13 を1回。KeyWait で離すまで待ち、長押しのリピートで何度も切らないようにする
*Volume_Up::
{
    Send "{F13}"
    KeyWait "Volume_Up"
}

*Volume_Down::
{
    Send "{F13}"
    KeyWait "Volume_Down"
}

; 離したときの元のキーも止める
*Volume_Up Up::Return
*Volume_Down Up::Return

; 手で止める（音量キーが元に戻る）
^!q::ExitApp

; ── KanaDance のサーバが終わったら、変換もやめる ─────────────
; 黒い画面を閉じたあとも変換が残ると、PC の音量キーが効かないままになるため。
startedAt := A_TickCount
SetTimer(WatchServer, 3000)

WatchServer() {
    global startedAt
    ; 起動してしばらくは、サーバが立ち上がるのを待つ
    if (A_TickCount - startedAt < 30000)
        return
    try {
        for proc in ComObjGet("winmgmts:").ExecQuery("SELECT CommandLine FROM Win32_Process WHERE Name LIKE 'py%.exe'") {
            if InStr(proc.CommandLine, "server.py")
                return
        }
    } catch {
        return   ; 調べられないときは止めない（展示中にリモコンが切れるほうが困る）
    }
    ExitApp
}
