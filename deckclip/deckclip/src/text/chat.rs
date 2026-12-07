//! Texts of the chats.

use super::texts;

texts! {
    // ─── The answer ───
    THINKING {
        en: "Thinking", zh: "思考中", tw: "思考中", ja: "考え中", ko: "생각 중", de: "Denkt nach", fr: "Réfléchit",
    }
    WRITING {
        en: "Writing", zh: "回答中", tw: "回答中", ja: "回答中", ko: "답변 중", de: "Schreibt", fr: "Rédige",
    }
    SUMMARIZING {
        en: "Summarizing earlier messages",
        zh: "正在总结较早的消息",
        tw: "正在總結較早的訊息",
        ja: "以前のメッセージを要約中",
        ko: "이전 메시지 요약 중",
        de: "Ältere Nachrichten werden zusammengefasst",
        fr: "Résumé des messages précédents",
    }
    SUMMARIZED {
        en: "Earlier messages summarized ({0})",
        zh: "已总结较早的 {0} 条消息",
        tw: "已總結較早的 {0} 則訊息",
        ja: "以前のメッセージ {0} 件を要約しました",
        ko: "이전 메시지 {0}개를 요약함",
        de: "Ältere Nachrichten zusammengefasst ({0})",
        fr: "Messages précédents résumés ({0})",
    }
    STOPPED {
        en: "Stopped", zh: "已停止", tw: "已停止", ja: "停止しました", ko: "중지됨", de: "Angehalten", fr: "Arrêté",
    }
    ANSWERED_ELSEWHERE {
        en: "Deck is still answering this chat; the answer will appear here.",
        zh: "Deck 正在回答这个对话，完成后会显示在这里。",
        tw: "Deck 正在回答這個對話，完成後會顯示在這裡。",
        ja: "Deck がこのチャットに回答中です。終わるとここに表示されます。",
        ko: "Deck이 이 대화에 답하고 있습니다. 끝나면 여기에 나타납니다.",
        de: "Deck beantwortet diesen Chat noch; die Antwort erscheint hier.",
        fr: "Deck répond encore à cette conversation ; la réponse apparaîtra ici.",
    }

    // ─── Permission ───
    MODE_ASK {
        en: "Always ask", zh: "每次都问", tw: "每次都問", ja: "毎回確認", ko: "항상 묻기", de: "Immer fragen", fr: "Toujours demander",
    }
    MODE_AUTO {
        en: "Auto", zh: "自动", tw: "自動", ja: "自動", ko: "자동", de: "Automatisch", fr: "Auto",
    }
    MODE_FULL {
        en: "Allow everything", zh: "全部允许", tw: "全部允許", ja: "すべて許可", ko: "모두 허용", de: "Alles erlauben", fr: "Tout autoriser",
    }
    ABOUT_ASK {
        en: "Asks before every change", zh: "改动前都会问你", tw: "改動前都會問你", ja: "変更の前に必ず確認", ko: "바꾸기 전에 항상 묻습니다", de: "Fragt vor jeder Änderung", fr: "Demande avant chaque modification",
    }
    ABOUT_AUTO {
        en: "Asks only before what cannot be undone",
        zh: "无法撤销的操作才会问你",
        tw: "無法還原的操作才會問你",
        ja: "取り消せない操作だけ確認",
        ko: "되돌릴 수 없는 작업만 묻습니다",
        de: "Fragt nur, wenn sich etwas nicht widerrufen lässt",
        fr: "Demande seulement avant ce qui est irréversible",
    }
    ABOUT_FULL {
        en: "Never asks", zh: "不再询问", tw: "不再詢問", ja: "確認しません", ko: "묻지 않습니다", de: "Fragt nie", fr: "Ne demande jamais",
    }
    PERMISSIONS {
        en: "What the AI may do", zh: "AI 的操作权限", tw: "AI 的操作權限", ja: "AI の操作権限", ko: "AI 권한", de: "Was die KI darf", fr: "Ce que l’IA peut faire",
    }
    ALLOW {
        en: "Allow", zh: "允许", tw: "允許", ja: "許可", ko: "허용", de: "Erlauben", fr: "Autoriser",
    }
    ALLOW_FOR_CHAT {
        en: "Allow in this chat", zh: "在这个对话里都允许", tw: "在這個對話裡都允許", ja: "このチャットでは許可", ko: "이 대화에서 허용", de: "In diesem Chat erlauben", fr: "Autoriser dans cette conversation",
    }
    DENY {
        en: "Do not allow", zh: "不允许", tw: "不允許", ja: "許可しない", ko: "허용 안 함", de: "Nicht erlauben", fr: "Refuser",
    }
    ALLOW_QUESTION {
        en: "Allow this?", zh: "允许吗？", tw: "允許嗎？", ja: "許可しますか？", ko: "허용할까요?", de: "Erlauben?", fr: "Autoriser ?",
    }
    NOT_ALLOWED {
        en: "Not allowed: {0}. Use --yes to allow everything.",
        zh: "未放行：{0}。加 --yes 可以全部放行。",
        tw: "未放行：{0}。加 --yes 可以全部放行。",
        ja: "許可しませんでした: {0}。すべて許可するには --yes を付けます。",
        ko: "허용 안 함: {0}. 모두 허용하려면 --yes를 붙이세요.",
        de: "Nicht erlaubt: {0}. Mit --yes wird alles erlaubt.",
        fr: "Refusé : {0}. Avec --yes, tout est autorisé.",
    }
    MORE_LINES {
        en: "… {0} more lines", zh: "… 还有 {0} 行", tw: "… 還有 {0} 行", ja: "… ほか {0} 行", ko: "… {0}줄 더 있음", de: "… {0} weitere Zeilen", fr: "… {0} lignes de plus",
    }

    // ─── Writing ───
    HINT_FIRST {
        en: "Ask anything — / for commands, @ for a clip, ? for keys",
        zh: "问点什么，/ 命令，@ 引用剪贴板，? 快捷键",
        tw: "問點什麼，/ 指令，@ 引用剪貼板，? 快速鍵",
        ja: "質問をどうぞ。/ コマンド、@ 項目、? キー操作",
        ko: "무엇이든 물어보세요. / 명령, @ 항목, ? 단축키",
        de: "Stellen Sie eine Frage – / Befehle, @ Zwischenablage, ? Tasten",
        fr: "Posez une question — / commandes, @ presse-papiers, ? touches",
    }
    HINT_NEXT {
        en: "Reply", zh: "继续对话", tw: "繼續對話", ja: "続けて入力", ko: "이어서 입력", de: "Antworten", fr: "Répondre",
    }
    HINT_WHILE_ANSWERING {
        en: "Write the next message; esc stops this answer",
        zh: "可以先写下一条，esc 停止回答",
        tw: "可以先寫下一則，esc 停止回答",
        ja: "次のメッセージを入力できます。esc で回答を停止",
        ko: "다음 메시지를 써 두세요. esc로 답변 중지",
        de: "Nächste Nachricht schreiben; esc hält die Antwort an",
        fr: "Écrivez la suite ; esc arrête la réponse",
    }
    QUEUED {
        en: "Next:", zh: "下一条：", tw: "下一則：", ja: "次:", ko: "다음:", de: "Als Nächstes:", fr: "Ensuite :",
    }
    PASTED_TEXT {
        en: "Pasted text, {0} lines", zh: "粘贴的文本，{0} 行", tw: "貼上的文字，{0} 行", ja: "ペーストしたテキスト、{0} 行", ko: "붙여넣은 텍스트, {0}줄", de: "Eingesetzter Text, {0} Zeilen", fr: "Texte collé, {0} lignes",
    }
    PIPED_INPUT {
        en: "Input, {0} lines", zh: "输入内容，{0} 行", tw: "輸入內容，{0} 行", ja: "入力、{0} 行", ko: "입력, {0}줄", de: "Eingabe, {0} Zeilen", fr: "Entrée, {0} lignes",
    }
    ESC_CLEARS {
        en: "Press esc again to clear", zh: "再按一次 esc 清空", tw: "再按一次 esc 清空", ja: "もう一度 esc で消去", ko: "esc를 한 번 더 누르면 지웁니다", de: "Noch einmal esc löscht den Text", fr: "Appuyez encore sur esc pour effacer",
    }
    AGAIN_QUITS {
        en: "Press ctrl+c again to quit", zh: "再按一次 ctrl+c 退出", tw: "再按一次 ctrl+c 結束", ja: "もう一度 ctrl+c で終了", ko: "ctrl+c를 한 번 더 누르면 끝냅니다", de: "Noch einmal ctrl+c beendet deckclip", fr: "Appuyez encore sur ctrl+c pour quitter",
    }
    EXITED {
        en: "Exit code {0}", zh: "退出码 {0}", tw: "結束碼 {0}", ja: "終了コード {0}", ko: "종료 코드 {0}", de: "Exitcode {0}", fr: "Code de sortie {0}",
    }

    // ─── Status ───
    NO_ACCOUNT {
        en: "No AI account yet — /login", zh: "还没有 AI 账户，输入 /login 添加", tw: "還沒有 AI 帳號，輸入 /login 加入", ja: "AI アカウントがありません。/login で追加", ko: "AI 계정이 없습니다. /login으로 추가", de: "Noch kein KI-Konto – /login", fr: "Aucun compte IA — /login",
    }
    CONTEXT {
        en: "{0}% of context", zh: "上下文 {0}%", tw: "上下文 {0}%", ja: "コンテキスト {0}%", ko: "컨텍스트 {0}%", de: "Kontext {0} %", fr: "Contexte {0} %",
    }

    // ─── Commands ───
    SLASH_NEW {
        en: "Start a new chat", zh: "开始新对话", tw: "開始新對話", ja: "新しいチャットを始める", ko: "새 대화 시작", de: "Neuen Chat beginnen", fr: "Commencer une conversation",
    }
    SLASH_RESUME {
        en: "Continue an earlier chat", zh: "继续以前的对话", tw: "繼續以前的對話", ja: "以前のチャットを続ける", ko: "이전 대화 이어가기", de: "Früheren Chat fortsetzen", fr: "Reprendre une conversation",
    }
    SLASH_MODEL {
        en: "Change the model, here and in Deck", zh: "更换模型，Deck 同步生效", tw: "更換模型，Deck 同步生效", ja: "モデルを変更（Deck にも反映）", ko: "모델 바꾸기 (Deck에도 적용)", de: "Modell ändern, hier und in Deck", fr: "Changer de modèle, ici et dans Deck",
    }
    SLASH_PERMISSIONS {
        en: "Choose what the AI may do without asking", zh: "设定 AI 的操作权限", tw: "設定 AI 的操作權限", ja: "AI が確認なしでできることを選ぶ", ko: "AI가 묻지 않고 할 수 있는 일 정하기", de: "Festlegen, was die KI ohne Rückfrage darf", fr: "Choisir ce que l’IA fait sans demander",
    }
    SLASH_COMPACT {
        en: "Summarize the chat to free up context", zh: "总结对话，腾出上下文", tw: "總結對話，騰出上下文", ja: "チャットを要約してコンテキストを空ける", ko: "대화를 요약해 컨텍스트 비우기", de: "Chat zusammenfassen und Kontext frei machen", fr: "Résumer la conversation pour libérer du contexte",
    }
    SLASH_COPY {
        en: "Copy the last answer", zh: "复制最后一条回答", tw: "複製最後一則回答", ja: "最後の回答をコピー", ko: "마지막 답변 복사", de: "Letzte Antwort kopieren", fr: "Copier la dernière réponse",
    }
    SLASH_EXPORT {
        en: "Save the chat as Markdown", zh: "把对话存成 Markdown", tw: "把對話存成 Markdown", ja: "チャットを Markdown で保存", ko: "대화를 Markdown으로 저장", de: "Chat als Markdown sichern", fr: "Enregistrer la conversation en Markdown",
    }
    SLASH_RENAME {
        en: "Rename the chat", zh: "重命名对话", tw: "重新命名對話", ja: "チャットの名前を変更", ko: "대화 이름 바꾸기", de: "Chat umbenennen", fr: "Renommer la conversation",
    }
    SLASH_USAGE {
        en: "Show how much of each plan is used", zh: "查看订阅用量", tw: "檢視訂閱用量", ja: "プランの使用量を表示", ko: "플랜 사용량 보기", de: "Verbrauch der Abos anzeigen", fr: "Voir l’utilisation des abonnements",
    }
    SLASH_LOGIN {
        en: "Add or change AI accounts", zh: "添加或更改 AI 账户", tw: "加入或更改 AI 帳號", ja: "AI アカウントを追加・変更", ko: "AI 계정 추가 및 변경", de: "KI-Konten hinzufügen oder ändern", fr: "Ajouter ou modifier des comptes IA",
    }
    SLASH_SOUND {
        en: "Turn the sound after an answer on or off", zh: "开关回答完成的提示音", tw: "開關回答完成的提示音", ja: "回答完了の音を切り替え", ko: "답변 완료 소리 켜고 끄기", de: "Ton nach einer Antwort ein- oder ausschalten", fr: "Activer ou couper le son de fin de réponse",
    }
    SLASH_HELP {
        en: "Show the keys", zh: "查看快捷键", tw: "檢視快速鍵", ja: "キー操作を表示", ko: "단축키 보기", de: "Tasten anzeigen", fr: "Voir les touches",
    }
    SLASH_QUIT {
        en: "Quit", zh: "退出", tw: "結束", ja: "終了", ko: "끝내기", de: "Beenden", fr: "Quitter",
    }
    ARGUMENT_MODEL {
        en: "[name]", zh: "[名称]", tw: "[名稱]", ja: "[名前]", ko: "[이름]", de: "[Name]", fr: "[nom]",
    }
    ARGUMENT_FOCUS {
        en: "[what matters]", zh: "[要保留的重点]", tw: "[要保留的重點]", ja: "[残したい内容]", ko: "[남길 내용]", de: "[was wichtig ist]", fr: "[à retenir]",
    }
    ARGUMENT_FILE {
        en: "[file]", zh: "[文件]", tw: "[檔案]", ja: "[ファイル]", ko: "[파일]", de: "[Datei]", fr: "[fichier]",
    }
    ARGUMENT_TITLE {
        en: "[title]", zh: "[标题]", tw: "[標題]", ja: "[タイトル]", ko: "[제목]", de: "[Titel]", fr: "[titre]",
    }

    // ─── Keys ───
    KEY_COMMANDS {
        en: "commands", zh: "命令", tw: "指令", ja: "コマンド", ko: "명령", de: "Befehle", fr: "commandes",
    }
    KEY_CLIPS {
        en: "mention a clip", zh: "引用剪贴板记录", tw: "引用剪貼板記錄", ja: "項目を引用", ko: "항목 언급", de: "Eintrag erwähnen", fr: "citer un élément",
    }
    KEY_SHELL {
        en: "run a command and share its output", zh: "运行命令并附上输出", tw: "執行指令並附上輸出", ja: "コマンドを実行して出力を共有", ko: "명령을 실행하고 출력 공유", de: "Befehl ausführen und Ausgabe teilen", fr: "lancer une commande et partager sa sortie",
    }
    KEY_NEW_LINE {
        en: "new line", zh: "换行", tw: "換行", ja: "改行", ko: "줄바꿈", de: "neue Zeile", fr: "nouvelle ligne",
    }
    KEY_EARLIER {
        en: "earlier messages", zh: "之前写过的消息", tw: "之前寫過的訊息", ja: "以前のメッセージ", ko: "이전 메시지", de: "frühere Nachrichten", fr: "messages précédents",
    }
    KEY_SEARCH {
        en: "search earlier messages", zh: "搜索写过的消息", tw: "搜尋寫過的訊息", ja: "以前のメッセージを検索", ko: "이전 메시지 검색", de: "frühere Nachrichten suchen", fr: "chercher un message précédent",
    }
    KEY_PICTURE {
        en: "paste a picture from the clipboard", zh: "粘贴剪贴板里的图片", tw: "貼上剪貼板裡的圖片", ja: "クリップボードの画像をペースト", ko: "클립보드 이미지 붙여넣기", de: "Bild aus der Zwischenablage einsetzen", fr: "coller une image du presse-papiers",
    }
    KEY_EDITOR {
        en: "write in your editor", zh: "在编辑器里写", tw: "在編輯器裡寫", ja: "エディタで書く", ko: "편집기에서 쓰기", de: "im Editor schreiben", fr: "écrire dans votre éditeur",
    }
    KEY_PERMISSIONS {
        en: "change what the AI may do", zh: "切换 AI 的操作权限", tw: "切換 AI 的操作權限", ja: "AI の操作権限を切り替え", ko: "AI 권한 바꾸기", de: "ändern, was die KI darf", fr: "changer les droits de l’IA",
    }
    KEY_STOP {
        en: "stop the answer", zh: "停止回答", tw: "停止回答", ja: "回答を停止", ko: "답변 중지", de: "Antwort anhalten", fr: "arrêter la réponse",
    }
    KEY_CLEAR {
        en: "clear the window", zh: "清空窗口", tw: "清空視窗", ja: "ウインドウを消去", ko: "창 비우기", de: "Fenster leeren", fr: "vider la fenêtre",
    }
    KEY_QUIT {
        en: "quit", zh: "退出", tw: "結束", ja: "終了", ko: "끝내기", de: "beenden", fr: "quitter",
    }
    MENU_KEYS {
        en: "↑↓ move · ↵ choose · esc cancel", zh: "↑↓ 移动 · ↵ 选择 · esc 取消", tw: "↑↓ 移動 · ↵ 選擇 · esc 取消", ja: "↑↓ 移動 · ↵ 選択 · esc キャンセル", ko: "↑↓ 이동 · ↵ 선택 · esc 취소", de: "↑↓ bewegen · ↵ wählen · esc abbrechen", fr: "↑↓ déplacer · ↵ choisir · esc annuler",
    }

    // ─── What was done ───
    NEW_CHAT {
        en: "New chat", zh: "新对话", tw: "新對話", ja: "新しいチャット", ko: "새 대화", de: "Neuer Chat", fr: "Nouvelle conversation",
    }
    NOTHING_YET {
        en: "Nothing here yet", zh: "还没有内容", tw: "還沒有內容", ja: "まだ何もありません", ko: "아직 내용이 없습니다", de: "Noch nichts da", fr: "Rien pour l’instant",
    }
    COPIED {
        en: "Answer copied", zh: "已复制回答", tw: "已複製回答", ja: "回答をコピーしました", ko: "답변을 복사했습니다", de: "Antwort kopiert", fr: "Réponse copiée",
    }
    EXPORTED {
        en: "Saved as {0}", zh: "已存为 {0}", tw: "已存為 {0}", ja: "{0} に保存しました", ko: "{0}(으)로 저장함", de: "Gesichert als {0}", fr: "Enregistré sous {0}",
    }
    RENAMED {
        en: "Chat renamed", zh: "已重命名", tw: "已重新命名", ja: "名前を変更しました", ko: "이름을 바꿨습니다", de: "Chat umbenannt", fr: "Conversation renommée",
    }
    SOUND_ON {
        en: "Sound on", zh: "提示音已打开", tw: "提示音已開啟", ja: "音: オン", ko: "소리 켬", de: "Ton ein", fr: "Son activé",
    }
    SOUND_OFF {
        en: "Sound off", zh: "提示音已关闭", tw: "提示音已關閉", ja: "音: オフ", ko: "소리 끔", de: "Ton aus", fr: "Son coupé",
    }
    LOOKING_UP {
        en: "Looking it up", zh: "正在查询", tw: "正在查詢", ja: "確認中", ko: "확인 중", de: "Wird abgefragt", fr: "Vérification",
    }
    COME_BACK {
        en: "Continue this chat:", zh: "继续这个对话：", tw: "繼續這個對話：", ja: "このチャットを続けるには:", ko: "이 대화 이어가기:", de: "Diesen Chat fortsetzen:", fr: "Reprendre cette conversation :",
    }

    // ─── Earlier chats and messages ───
    EARLIER_MESSAGES {
        en: "Earlier messages", zh: "写过的消息", tw: "寫過的訊息", ja: "以前のメッセージ", ko: "이전 메시지", de: "Frühere Nachrichten", fr: "Messages précédents",
    }
    TYPE_TO_SEARCH {
        en: "Type to search", zh: "输入以搜索", tw: "輸入以搜尋", ja: "入力して検索", ko: "입력해서 검색", de: "Zum Suchen tippen", fr: "Tapez pour chercher",
    }
    SEARCH_CHATS {
        en: "Search chats", zh: "搜索对话", tw: "搜尋對話", ja: "チャットを検索", ko: "대화 검색", de: "Chats durchsuchen", fr: "Chercher une conversation",
    }
    ANSWERING {
        en: "answering", zh: "回答中", tw: "回答中", ja: "回答中", ko: "답변 중", de: "antwortet", fr: "répond",
    }
    WAS_NOT_ANSWERING {
        en: "No answer was being written", zh: "这个对话没有正在进行的回答", tw: "這個對話沒有正在進行的回答", ja: "回答中ではありませんでした", ko: "작성 중인 답변이 없었습니다", de: "Es wurde keine Antwort geschrieben", fr: "Aucune réponse n’était en cours",
    }
    DELETE_QUESTION {
        en: "Delete {0} chats? This cannot be undone.",
        zh: "删除 {0} 个对话？此操作无法撤销。",
        tw: "刪除 {0} 個對話？此操作無法還原。",
        ja: "{0} 件のチャットを削除しますか？ 取り消せません。",
        ko: "대화 {0}개를 삭제할까요? 되돌릴 수 없습니다.",
        de: "{0} Chats löschen? Das lässt sich nicht widerrufen.",
        fr: "Supprimer {0} conversations ? C’est irréversible.",
    }
    NOT_DELETED {
        en: "Nothing was deleted. Use --yes to delete without being asked.",
        zh: "没有删除。加 --yes 可以跳过确认。",
        tw: "沒有刪除。加 --yes 可以略過確認。",
        ja: "削除していません。確認を省くには --yes を付けます。",
        ko: "삭제하지 않았습니다. --yes를 붙이면 묻지 않습니다.",
        de: "Nichts gelöscht. Mit --yes entfällt die Rückfrage.",
        fr: "Rien n’a été supprimé. Avec --yes, aucune confirmation n’est demandée.",
    }
    DELETED {
        en: "Deleted: {0}", zh: "已删除 {0} 个对话", tw: "已刪除 {0} 個對話", ja: "{0} 件を削除しました", ko: "{0}개 삭제됨", de: "Gelöscht: {0}", fr: "Supprimées : {0}",
    }
    YOU {
        en: "You", zh: "你", tw: "你", ja: "あなた", ko: "나", de: "Sie", fr: "Vous",
    }

    // ─── Without a person ───
    RESUME_WHAT {
        en: "Name the chat to continue: deckclip -r <id> -p …, or -c for the newest.",
        zh: "请写明要继续的对话：deckclip -r <ID> -p …，最近一个用 -c。",
        tw: "請寫明要繼續的對話：deckclip -r <ID> -p …，最近一個用 -c。",
        ja: "続けるチャットを指定してください: deckclip -r <ID> -p …、最新なら -c。",
        ko: "이어갈 대화를 지정하세요: deckclip -r <ID> -p …, 최근 대화는 -c.",
        de: "Geben Sie den Chat an: deckclip -r <ID> -p …, oder -c für den neuesten.",
        fr: "Indiquez la conversation : deckclip -r <ID> -p …, ou -c pour la plus récente.",
    }
    WAIT_FOR_IT {
        en: "Deck is answering. Get the answer with: deckclip chats wait {0}",
        zh: "Deck 正在后台回答。取回答案：deckclip chats wait {0}",
        tw: "Deck 正在背景回答。取回答案：deckclip chats wait {0}",
        ja: "Deck が回答中です。答えを受け取るには: deckclip chats wait {0}",
        ko: "Deck이 답하고 있습니다. 답 받기: deckclip chats wait {0}",
        de: "Deck antwortet. Die Antwort erhalten Sie mit: deckclip chats wait {0}",
        fr: "Deck répond. Pour obtenir la réponse : deckclip chats wait {0}",
    }
    NOT_IN_A_PIPE {
        en: "A chat needs a terminal. To ask once, use deckclip -p \"…\".",
        zh: "对话需要在终端里进行。只问一次请用 deckclip -p \"…\"。",
        tw: "對話需要在終端機裡進行。只問一次請用 deckclip -p \"…\"。",
        ja: "チャットにはターミナルが必要です。一度だけ聞くには deckclip -p \"…\" を使います。",
        ko: "대화는 터미널에서만 됩니다. 한 번만 물으려면 deckclip -p \"…\"를 쓰세요.",
        de: "Ein Chat braucht ein Terminal. Einmal fragen: deckclip -p \"…\".",
        fr: "Une conversation a besoin d’un terminal. Pour une seule question : deckclip -p \"…\".",
    }
}
