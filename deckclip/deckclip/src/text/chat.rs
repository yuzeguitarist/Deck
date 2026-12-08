//! Texts of the chats.

use super::texts;

texts! {
    // ─── The answer ───
    STILL_WAITING {
        en: "Waiting for {0}", zh: "正在等待 {0}", tw: "正在等待 {0}", ja: "{0} を待っています", ko: "{0} 기다리는 중", de: "Wartet auf {0}", fr: "En attente de {0}",
    }
    THINKING {
        en: "Thinking", zh: "正在思考", tw: "正在思考", ja: "思考中", ko: "생각하는 중", de: "Denkt nach", fr: "Réflexion",
    }
    WRITING {
        en: "Responding", zh: "正在回复", tw: "正在回覆", ja: "回答中", ko: "답변하는 중", de: "Antwortet", fr: "Réponse en cours",
    }
    RUNNING {
        en: "Running", zh: "正在运行", tw: "正在執行", ja: "実行中", ko: "실행 중", de: "Läuft", fr: "En cours",
    }
    SUMMARIZING {
        en: "Summarizing earlier messages", zh: "正在为较早的消息生成摘要", tw: "正在為較早的訊息產生摘要", ja: "以前のメッセージを要約中", ko: "이전 메시지 요약 중", de: "Frühere Nachrichten werden zusammengefasst", fr: "Résumé des messages précédents",
    }
    SUMMARIZED {
        en: "Earlier messages summarized: {0}",
        zh: "已为较早的 {0} 条消息生成摘要",
        tw: "已為較早的 {0} 則訊息產生摘要",
        ja: "以前のメッセージ {0} 件を要約しました",
        ko: "이전 메시지 {0}개 요약됨",
        de: "Frühere Nachrichten zusammengefasst: {0}",
        fr: "Messages précédents résumés : {0}",
    }
    STOPPED {
        en: "Stopped", zh: "已停止", tw: "已停止", ja: "停止しました", ko: "중지됨", de: "Angehalten", fr: "Arrêté",
    }
    COPY {
        en: "Copy", zh: "复制", tw: "複製", ja: "コピー", ko: "복사", de: "Kopieren", fr: "Copier",
    }
    TRY_AGAIN {
        en: "Regenerate", zh: "重新生成", tw: "重新產生", ja: "再生成", ko: "다시 생성", de: "Neu generieren", fr: "Régénérer",
    }
    TO_OPEN {
        en: "ctrl+o to expand", zh: "ctrl+o 展开", tw: "ctrl+o 展開", ja: "ctrl+o で展開", ko: "ctrl+o 펼치기", de: "ctrl+o zum Einblenden", fr: "ctrl+o pour développer",
    }
    TO_THE_END {
        en: "Jump to latest", zh: "跳到最新消息", tw: "跳到最新訊息", ja: "最新へ移動", ko: "최신으로 이동", de: "Zum Neuesten", fr: "Aller au plus récent",
    }
    ANSWERED_ELSEWHERE {
        en: "Deck is responding", zh: "Deck 正在回复", tw: "Deck 正在回覆", ja: "Deck が回答中", ko: "Deck이 답변하는 중", de: "Deck antwortet", fr: "Deck répond",
    }

    // ─── Permission ───
    MODE_ASK {
        en: "Ask every time", zh: "每次询问", tw: "每次詢問", ja: "毎回確認", ko: "매번 묻기", de: "Jedes Mal fragen", fr: "Toujours demander",
    }
    MODE_AUTO {
        en: "Auto", zh: "自动", tw: "自動", ja: "自動", ko: "자동", de: "Automatisch", fr: "Auto",
    }
    MODE_FULL {
        en: "Always allow", zh: "始终允许", tw: "永遠允許", ja: "常に許可", ko: "항상 허용", de: "Immer erlauben", fr: "Toujours autoriser",
    }
    ABOUT_ASK {
        en: "Asks before making any change", zh: "在更改任何内容前询问", tw: "在更改任何內容前詢問", ja: "変更を加える前に確認します", ko: "변경하기 전에 묻습니다", de: "Fragt vor jeder Änderung", fr: "Demande avant toute modification",
    }
    ABOUT_AUTO {
        en: "Asks only before actions that can’t be undone",
        zh: "仅在操作无法撤销时询问",
        tw: "僅在操作無法還原時詢問",
        ja: "取り消せない操作の前にのみ確認します",
        ko: "실행 취소할 수 없는 작업 전에만 묻습니다",
        de: "Fragt nur vor Aktionen, die nicht widerrufen werden können",
        fr: "Demande uniquement avant les actions irréversibles",
    }
    ABOUT_FULL {
        en: "Performs all actions without asking",
        zh: "执行所有操作而不询问",
        tw: "執行所有操作而不詢問",
        ja: "確認せずにすべての操作を実行します",
        ko: "묻지 않고 모든 작업을 실행합니다",
        de: "Führt alle Aktionen ohne Rückfrage aus",
        fr: "Effectue toutes les actions sans demander",
    }
    PERMISSIONS {
        en: "Permissions", zh: "操作权限", tw: "操作權限", ja: "操作の権限", ko: "작업 권한", de: "Berechtigungen", fr: "Autorisations",
    }
    ALLOW {
        en: "Allow", zh: "允许", tw: "允許", ja: "許可", ko: "허용", de: "Erlauben", fr: "Autoriser",
    }
    ALLOW_FOR_CHAT {
        en: "Always allow “{0}” in this chat", zh: "在此对话中始终允许“{0}”", tw: "在此對話中永遠允許「{0}」", ja: "このチャットでは「{0}」を常に許可", ko: "이 대화에서 ‘{0}’ 항상 허용", de: "„{0}“ in diesem Chat immer erlauben", fr: "Toujours autoriser « {0} » dans cette conversation",
    }
    DENY {
        en: "Deny and give feedback…", zh: "拒绝并提供反馈…", tw: "拒絕並提供意見…", ja: "拒否してフィードバックを送る…", ko: "거부하고 피드백 보내기…", de: "Ablehnen und Feedback geben …", fr: "Refuser et donner un avis…",
    }
    INSTEAD {
        en: "Feedback (optional)", zh: "反馈（可选）", tw: "意見（選填）", ja: "フィードバック（オプション）", ko: "피드백(선택 사항)", de: "Feedback (optional)", fr: "Avis (facultatif)",
    }
    ALLOW_QUESTION {
        en: "Allow this action?", zh: "允许此操作？", tw: "允許此操作？", ja: "この操作を許可しますか？", ko: "이 작업을 허용할까요?", de: "Diese Aktion erlauben?", fr: "Autoriser cette action ?",
    }
    NOT_ALLOWED {
        en: "Not allowed: {0}. To allow all actions, add --yes.",
        zh: "未允许：{0}。若要允许所有操作，请添加 --yes。",
        tw: "未允許：{0}。若要允許所有操作，請加上 --yes。",
        ja: "許可されていません: {0}。すべての操作を許可するには --yes を追加します。",
        ko: "허용되지 않음: {0}. 모든 작업을 허용하려면 --yes를 추가하세요.",
        de: "Nicht erlaubt: {0}. Um alle Aktionen zu erlauben, fügen Sie --yes hinzu.",
        fr: "Non autorisé : {0}. Pour autoriser toutes les actions, ajoutez --yes.",
    }
    MORE_LINES {
        en: "… {0} more lines", zh: "… 另有 {0} 行", tw: "… 另有 {0} 行", ja: "… ほか {0} 行", ko: "… {0}줄 더 있음", de: "… {0} weitere Zeilen", fr: "… {0} lignes de plus",
    }

    // ─── Writing ───
    HINT_FIRST {
        en: "Ask anything", zh: "询问任何问题", tw: "詢問任何問題", ja: "何でも質問できます", ko: "무엇이든 물어보세요", de: "Stellen Sie eine Frage", fr: "Posez une question",
    }
    HINT_NEXT {
        en: "Ask a follow-up", zh: "继续提问", tw: "繼續提問", ja: "続けて質問", ko: "이어서 질문하기", de: "Weiterfragen", fr: "Poser une autre question",
    }
    HINT_WHILE_ANSWERING {
        en: "Enter the next message", zh: "输入下一条消息", tw: "輸入下一則訊息", ja: "次のメッセージを入力", ko: "다음 메시지 입력", de: "Nächste Nachricht eingeben", fr: "Saisir le message suivant",
    }
    QUEUED {
        en: "Queued", zh: "等待发送", tw: "等待傳送", ja: "送信待ち", ko: "전송 대기 중", de: "In der Warteschlange", fr: "En attente d’envoi",
    }
    PASTED_TEXT {
        en: "Pasted text · {0} lines", zh: "粘贴的文本 · {0} 行", tw: "貼上的文字 · {0} 行", ja: "ペーストしたテキスト · {0} 行", ko: "붙여넣은 텍스트 · {0}줄", de: "Eingesetzter Text · {0} Zeilen", fr: "Texte collé · {0} lignes",
    }
    PIPED_INPUT {
        en: "Input · {0} lines", zh: "输入内容 · {0} 行", tw: "輸入內容 · {0} 行", ja: "入力 · {0} 行", ko: "입력 · {0}줄", de: "Eingabe · {0} Zeilen", fr: "Entrée · {0} lignes",
    }
    ESC_CLEARS {
        en: "Press esc again to clear", zh: "再按一次 esc 以清空", tw: "再按一次 esc 以清空", ja: "もう一度 esc で消去", ko: "esc를 한 번 더 눌러 지우기", de: "Zum Löschen erneut esc drücken", fr: "Appuyez encore sur esc pour effacer",
    }
    AGAIN_QUITS {
        en: "Press ctrl+c again to quit", zh: "再按一次 ctrl+c 以退出", tw: "再按一次 ctrl+c 以結束", ja: "もう一度 ctrl+c で終了", ko: "ctrl+c를 한 번 더 눌러 종료", de: "Zum Beenden erneut ctrl+c drücken", fr: "Appuyez encore sur ctrl+c pour quitter",
    }
    ESC_EDITS {
        en: "Press esc again to edit a message",
        zh: "再按一次 esc 以编辑消息",
        tw: "再按一次 esc 以編輯訊息",
        ja: "もう一度 esc でメッセージを編集",
        ko: "esc를 한 번 더 눌러 메시지 편집",
        de: "Zum Bearbeiten einer Nachricht erneut esc drücken",
        fr: "Appuyez encore sur esc pour modifier un message",
    }
    EDITING {
        en: "Edit message", zh: "编辑消息", tw: "編輯訊息", ja: "メッセージを編集", ko: "메시지 편집", de: "Nachricht bearbeiten", fr: "Modifier le message",
    }
    SHELL_MODE {
        en: "Run a command", zh: "运行命令", tw: "執行指令", ja: "コマンドを実行", ko: "명령 실행", de: "Befehl ausführen", fr: "Exécuter une commande",
    }
    STASHED {
        en: "Message set aside. Press ctrl+s to restore it.",
        zh: "已暂存消息。按 ctrl+s 以恢复。",
        tw: "已暫存訊息。按 ctrl+s 以復原。",
        ja: "メッセージを一時保存しました。ctrl+s で戻します。",
        ko: "메시지를 임시 저장했습니다. ctrl+s로 복원합니다.",
        de: "Nachricht zurückgelegt. Zum Wiederherstellen ctrl+s drücken.",
        fr: "Message mis de côté. Appuyez sur ctrl+s pour le rétablir.",
    }
    ATTACH_COPIED {
        en: "attach copied item", zh: "附加刚复制的内容", tw: "附加剛複製的內容", ja: "コピーした項目を添付", ko: "복사한 항목 첨부", de: "Kopiertes anhängen", fr: "joindre l’élément copié",
    }
    HAS_STASH {
        en: "1 message set aside", zh: "1 条暂存消息", tw: "1 則暫存訊息", ja: "一時保存 1 件", ko: "임시 저장 1개", de: "1 Nachricht zurückgelegt", fr: "1 message mis de côté",
    }
    AFTER_THIS {
        en: "Wait for the current task to finish",
        zh: "请等待当前操作完成",
        tw: "請等待目前操作完成",
        ja: "現在の処理が完了するまでお待ちください",
        ko: "현재 작업이 끝날 때까지 기다리세요",
        de: "Warten Sie, bis der aktuelle Vorgang beendet ist",
        fr: "Attendez la fin de l’opération en cours",
    }
    EXITED {
        en: "Exit code {0}", zh: "退出码 {0}", tw: "結束碼 {0}", ja: "終了コード {0}", ko: "종료 코드 {0}", de: "Exitcode {0}", fr: "Code de sortie {0}",
    }

    // ─── Status ───
    NO_ACCOUNT {
        en: "Add an AI account", zh: "添加 AI 账户", tw: "加入 AI 帳號", ja: "AI アカウントを追加", ko: "AI 계정 추가", de: "KI-Konto hinzufügen", fr: "Ajouter un compte IA",
    }
    CONTEXT {
        en: "{0}% context used", zh: "已用上下文 {0}%", tw: "已用上下文 {0}%", ja: "コンテキスト {0}% 使用", ko: "컨텍스트 {0}% 사용", de: "{0} % Kontext belegt", fr: "{0} % du contexte utilisé",
    }

    // ─── Commands ───
    SLASH_NEW {
        en: "Start a new chat", zh: "开始新对话", tw: "開始新對話", ja: "新規チャットを開始", ko: "새로운 대화 시작", de: "Neuen Chat beginnen", fr: "Commencer une conversation",
    }
    SLASH_RESUME {
        en: "Resume a previous chat", zh: "继续以往的对话", tw: "繼續以往的對話", ja: "以前のチャットを再開", ko: "이전 대화 재개", de: "Früheren Chat fortsetzen", fr: "Reprendre une conversation",
    }
    SLASH_MODEL {
        en: "Change the model", zh: "更改模型", tw: "更改模型", ja: "モデルを変更", ko: "모델 변경", de: "Modell ändern", fr: "Changer de modèle",
    }
    SLASH_PERMISSIONS {
        en: "Change permissions", zh: "更改操作权限", tw: "更改操作權限", ja: "操作の権限を変更", ko: "작업 권한 변경", de: "Berechtigungen ändern", fr: "Modifier les autorisations",
    }
    SLASH_COMPACT {
        en: "Summarize the chat to free up context",
        zh: "为对话生成摘要以释放上下文",
        tw: "為對話產生摘要以釋放上下文",
        ja: "チャットを要約してコンテキストを解放",
        ko: "대화를 요약하여 컨텍스트 확보",
        de: "Chat zusammenfassen, um Kontext freizugeben",
        fr: "Résumer la conversation pour libérer du contexte",
    }
    SLASH_COPY {
        en: "Copy the last response", zh: "复制最后一条回复", tw: "複製最後一則回覆", ja: "最後の回答をコピー", ko: "마지막 답변 복사", de: "Letzte Antwort kopieren", fr: "Copier la dernière réponse",
    }
    SLASH_EXPORT {
        en: "Export the chat as Markdown", zh: "将对话导出为 Markdown", tw: "將對話匯出為 Markdown", ja: "チャットを Markdown として書き出す", ko: "대화를 Markdown으로 내보내기", de: "Chat als Markdown exportieren", fr: "Exporter la conversation en Markdown",
    }
    SLASH_RENAME {
        en: "Rename the chat", zh: "重命名对话", tw: "重新命名對話", ja: "チャットの名前を変更", ko: "대화 이름 바꾸기", de: "Chat umbenennen", fr: "Renommer la conversation",
    }
    SLASH_USAGE {
        en: "Show subscription usage", zh: "显示订阅用量", tw: "顯示訂閱用量", ja: "サブスクリプションの使用量を表示", ko: "구독 사용량 보기", de: "Abo-Nutzung anzeigen", fr: "Afficher l’utilisation des abonnements",
    }
    SLASH_RETRY {
        en: "Regenerate the last response", zh: "重新生成最后一条回复", tw: "重新產生最後一則回覆", ja: "最後の回答を再生成", ko: "마지막 답변 다시 생성", de: "Letzte Antwort neu generieren", fr: "Régénérer la dernière réponse",
    }
    SLASH_EDIT {
        en: "Edit and resend a message", zh: "编辑并重新发送消息", tw: "編輯並重新傳送訊息", ja: "メッセージを編集して再送信", ko: "메시지를 편집하고 다시 보내기", de: "Nachricht bearbeiten und erneut senden", fr: "Modifier et renvoyer un message",
    }
    SLASH_FIND {
        en: "Find in the chat", zh: "在对话中查找", tw: "在對話中尋找", ja: "チャット内を検索", ko: "대화에서 찾기", de: "Im Chat suchen", fr: "Rechercher dans la conversation",
    }
    SLASH_DETAILS {
        en: "Show or hide all details", zh: "显示或隐藏所有详细信息", tw: "顯示或隱藏所有詳細資訊", ja: "すべての詳細を表示または非表示", ko: "모든 세부사항 보기 또는 가리기", de: "Alle Details ein- oder ausblenden", fr: "Afficher ou masquer tous les détails",
    }
    SLASH_ATTACH {
        en: "Attach a file or folder", zh: "附加文件或文件夹", tw: "附加檔案或檔案夾", ja: "ファイルやフォルダを添付", ko: "파일 또는 폴더 첨부", de: "Datei oder Ordner anhängen", fr: "Joindre un fichier ou un dossier",
    }
    SLASH_PASTE {
        en: "Attach clipboard content", zh: "附加剪贴板内容", tw: "附加剪貼板內容", ja: "クリップボードの内容を添付", ko: "클립보드 내용 첨부", de: "Inhalt der Zwischenablage anhängen", fr: "Joindre le contenu du presse-papiers",
    }
    SLASH_EDITOR {
        en: "Write in an editor", zh: "在编辑器中撰写", tw: "在編輯器中撰寫", ja: "エディタで作成", ko: "편집기에서 작성", de: "In einem Editor schreiben", fr: "Rédiger dans un éditeur",
    }
    SLASH_LOGIN {
        en: "Manage AI accounts", zh: "管理 AI 账户", tw: "管理 AI 帳號", ja: "AI アカウントを管理", ko: "AI 계정 관리", de: "KI-Konten verwalten", fr: "Gérer les comptes IA",
    }
    SLASH_SOUND {
        en: "Turn the completion sound on or off",
        zh: "打开或关闭完成提示音",
        tw: "開啟或關閉完成提示音",
        ja: "完了音をオンまたはオフ",
        ko: "완료 알림음 켬 또는 끔",
        de: "Ton bei Abschluss ein- oder ausschalten",
        fr: "Activer ou désactiver le son de fin",
    }
    SLASH_HELP {
        en: "Show keyboard shortcuts", zh: "显示键盘快捷键", tw: "顯示鍵盤快速鍵", ja: "キーボードショートカットを表示", ko: "키보드 단축키 보기", de: "Tastaturkurzbefehle anzeigen", fr: "Afficher les raccourcis clavier",
    }
    SLASH_QUIT {
        en: "Quit", zh: "退出", tw: "結束", ja: "終了", ko: "끝내기", de: "Beenden", fr: "Quitter",
    }
    GROUP_CHAT {
        en: "Chat", zh: "对话", tw: "對話", ja: "チャット", ko: "대화", de: "Chat", fr: "Conversation",
    }
    GROUP_MODEL {
        en: "Model and accounts", zh: "模型与账户", tw: "模型與帳號", ja: "モデルとアカウント", ko: "모델 및 계정", de: "Modell und Konten", fr: "Modèle et comptes",
    }
    GROUP_MESSAGES {
        en: "Messages", zh: "消息", tw: "訊息", ja: "メッセージ", ko: "메시지", de: "Nachrichten", fr: "Messages",
    }
    GROUP_APP {
        en: "deckclip", zh: "deckclip", tw: "deckclip", ja: "deckclip", ko: "deckclip", de: "deckclip", fr: "deckclip",
    }
    ACTIONS {
        en: "All actions", zh: "所有操作", tw: "所有操作", ja: "すべての操作", ko: "모든 작업", de: "Alle Aktionen", fr: "Toutes les actions",
    }
    ARGUMENT_MODEL {
        en: "[name]", zh: "[名称]", tw: "[名稱]", ja: "[名前]", ko: "[이름]", de: "[Name]", fr: "[nom]",
    }
    ARGUMENT_FOCUS {
        en: "[focus]", zh: "[重点]", tw: "[重點]", ja: "[重点]", ko: "[중점]", de: "[Schwerpunkt]", fr: "[sujet]",
    }
    ARGUMENT_FILE {
        en: "[file]", zh: "[文件]", tw: "[檔案]", ja: "[ファイル]", ko: "[파일]", de: "[Datei]", fr: "[fichier]",
    }
    ARGUMENT_PATH {
        en: "[path]", zh: "[路径]", tw: "[路徑]", ja: "[パス]", ko: "[경로]", de: "[Pfad]", fr: "[chemin]",
    }
    PATH {
        en: "Path", zh: "路径", tw: "路徑", ja: "パス", ko: "경로", de: "Pfad", fr: "Chemin",
    }
    ARGUMENT_TITLE {
        en: "[title]", zh: "[标题]", tw: "[標題]", ja: "[タイトル]", ko: "[제목]", de: "[Titel]", fr: "[titre]",
    }

    // ─── Keys ───
    KEY_COMMANDS {
        en: "commands", zh: "命令", tw: "指令", ja: "コマンド", ko: "명령", de: "Befehle", fr: "commandes",
    }
    KEY_CLIPS {
        en: "mention a clipboard item", zh: "提及剪贴板记录", tw: "提及剪貼板記錄", ja: "クリップボード項目を参照", ko: "클립보드 항목 멘션", de: "Zwischenablageobjekt erwähnen", fr: "mentionner un élément du presse-papiers",
    }
    KEY_SHELL {
        en: "run a command and attach its output",
        zh: "运行命令并附加输出",
        tw: "執行指令並附加輸出",
        ja: "コマンドを実行して出力を添付",
        ko: "명령어를 실행하고 출력 첨부",
        de: "Befehl ausführen und Ausgabe anhängen",
        fr: "exécuter une commande et joindre le résultat",
    }
    KEY_NEW_LINE {
        en: "new line", zh: "换行", tw: "換行", ja: "改行", ko: "줄바꿈", de: "neue Zeile", fr: "nouvelle ligne",
    }
    KEY_EARLIER {
        en: "previous messages", zh: "以往的消息", tw: "以往的訊息", ja: "以前のメッセージ", ko: "이전 메시지", de: "frühere Nachrichten", fr: "messages précédents",
    }
    KEY_SEARCH {
        en: "search previous messages", zh: "搜索以往的消息", tw: "搜尋以往的訊息", ja: "以前のメッセージを検索", ko: "이전 메시지 검색", de: "frühere Nachrichten durchsuchen", fr: "rechercher dans les messages précédents",
    }
    KEY_PICTURE {
        en: "paste an image", zh: "粘贴图片", tw: "貼上圖片", ja: "画像をペースト", ko: "이미지 붙여넣기", de: "Bild einsetzen", fr: "coller une image",
    }
    KEY_EDITOR {
        en: "write in an editor", zh: "在编辑器中撰写", tw: "在編輯器中撰寫", ja: "エディタで作成", ko: "편집기에서 작성", de: "in einem Editor schreiben", fr: "rédiger dans un éditeur",
    }
    KEY_PERMISSIONS {
        en: "switch permissions", zh: "切换操作权限", tw: "切換操作權限", ja: "操作の権限を切り替える", ko: "작업 권한 전환", de: "Berechtigungen wechseln", fr: "changer d’autorisations",
    }
    KEY_STOP {
        en: "stop the response", zh: "停止回复", tw: "停止回覆", ja: "回答を停止", ko: "답변 중단", de: "Antwort stoppen", fr: "arrêter la réponse",
    }
    KEY_QUIT {
        en: "quit", zh: "退出", tw: "結束", ja: "終了", ko: "끝내기", de: "beenden", fr: "quitter",
    }
    KEY_STASH {
        en: "set the message aside or restore it",
        zh: "暂存或恢复消息",
        tw: "暫存或復原訊息",
        ja: "メッセージを一時保存または戻す",
        ko: "메시지 임시 저장 또는 복원",
        de: "Nachricht zurücklegen oder wiederherstellen",
        fr: "mettre le message de côté ou le rétablir",
    }
    KEY_UNDO {
        en: "undo", zh: "撤销", tw: "還原", ja: "取り消す", ko: "실행 취소", de: "widerrufen", fr: "annuler",
    }
    KEY_READ {
        en: "browse the chat with the arrow keys",
        zh: "使用方向键浏览对话",
        tw: "使用方向鍵瀏覽對話",
        ja: "矢印キーでチャットを閲覧",
        ko: "화살표 키로 대화 탐색",
        de: "mit den Pfeiltasten durch den Chat bewegen",
        fr: "parcourir la conversation avec les flèches",
    }
    KEY_PAGE {
        en: "scroll", zh: "翻页", tw: "翻頁", ja: "スクロール", ko: "스크롤", de: "blättern", fr: "faire défiler",
    }
    KEY_JUMP {
        en: "previous or next question", zh: "上一个或下一个问题", tw: "上一個或下一個問題", ja: "前または次の質問", ko: "이전 또는 다음 질문", de: "vorherige oder nächste Frage", fr: "question précédente ou suivante",
    }
    KEY_FIND {
        en: "find", zh: "查找", tw: "尋找", ja: "検索", ko: "찾기", de: "suchen", fr: "rechercher",
    }
    KEY_DETAILS {
        en: "show or hide all details", zh: "显示或隐藏所有详细信息", tw: "顯示或隱藏所有詳細資訊", ja: "すべての詳細を表示または非表示", ko: "모든 세부사항 보기 또는 가리기", de: "alle Details ein- oder ausblenden", fr: "afficher ou masquer tous les détails",
    }
    KEY_EDIT {
        en: "edit a previous message", zh: "编辑以往的消息", tw: "編輯以往的訊息", ja: "以前のメッセージを編集", ko: "이전 메시지 편집", de: "frühere Nachricht bearbeiten", fr: "modifier un message précédent",
    }
    KEY_ACTIONS {
        en: "all actions", zh: "所有操作", tw: "所有操作", ja: "すべての操作", ko: "모든 작업", de: "alle Aktionen", fr: "toutes les actions",
    }
    KEYS {
        en: "Keyboard shortcuts", zh: "键盘快捷键", tw: "鍵盤快速鍵", ja: "キーボードショートカット", ko: "키보드 단축키", de: "Tastaturkurzbefehle", fr: "Raccourcis clavier",
    }
    KEYS_WRITING {
        en: "Writing", zh: "撰写", tw: "撰寫", ja: "作成", ko: "작성", de: "Schreiben", fr: "Rédaction",
    }
    KEYS_READING {
        en: "Browsing", zh: "浏览", tw: "瀏覽", ja: "閲覧", ko: "탐색", de: "Ansehen", fr: "Navigation",
    }
    KEYS_OTHER {
        en: "Other", zh: "其他", tw: "其他", ja: "その他", ko: "기타", de: "Sonstiges", fr: "Autres",
    }
    MOUSE {
        en: "Click for details · drag to copy · option or shift for terminal selection",
        zh: "点按显示详细信息 · 拖移复制文本 · 按住 option 或 shift 使用终端选择",
        tw: "按一下顯示詳細資訊 · 拖移複製文字 · 按住 option 或 shift 使用終端機選取",
        ja: "クリックで詳細 · ドラッグでコピー · option または shift でターミナルの選択",
        ko: "클릭: 세부사항 · 드래그: 복사 · option 또는 shift: 터미널 선택",
        de: "Klicken: Details · Ziehen: Kopieren · Wahl/Umschalt: Terminalauswahl",
        fr: "Clic : détails · glisser : copier · option ou maj : sélection du terminal",
    }
    MENU_KEYS {
        en: "↑↓ move · enter choose · esc cancel", zh: "↑↓ 移动 · enter 选择 · esc 取消", tw: "↑↓ 移動 · enter 選擇 · esc 取消", ja: "↑↓ 移動 · enter 選択 · esc キャンセル", ko: "↑↓ 이동 · enter 선택 · esc 취소", de: "↑↓ bewegen · enter wählen · esc abbrechen", fr: "↑↓ déplacer · enter choisir · esc annuler",
    }
    HOME_KEYS {
        en: "↓ select · / commands · ? shortcuts",
        zh: "↓ 选择 · / 命令 · ? 快捷键",
        tw: "↓ 選擇 · / 指令 · ? 快速鍵",
        ja: "↓ 選択 · / コマンド · ? ショートカット",
        ko: "↓ 선택 · / 명령어 · ? 단축키",
        de: "↓ auswählen · / Befehle · ? Kurzbefehle",
        fr: "↓ sélectionner · / commandes · ? raccourcis",
    }
    IDLE_KEYS {
        en: "/ commands · @ clipboard · ? shortcuts",
        zh: "/ 命令 · @ 剪贴板 · ? 快捷键",
        tw: "/ 指令 · @ 剪貼板 · ? 快速鍵",
        ja: "/ コマンド · @ クリップボード · ? ショートカット",
        ko: "/ 명령어 · @ 클립보드 · ? 단축키",
        de: "/ Befehle · @ Zwischenablage · ? Kurzbefehle",
        fr: "/ commandes · @ presse-papiers · ? raccourcis",
    }
    WRITING_KEYS {
        en: "enter send · shift+enter new line",
        zh: "enter 发送 · shift+enter 换行",
        tw: "enter 傳送 · shift+enter 換行",
        ja: "enter 送信 · shift+enter 改行",
        ko: "enter 보내기 · shift+enter 줄바꿈",
        de: "enter senden · shift+enter neue Zeile",
        fr: "enter envoyer · shift+enter nouvelle ligne",
    }
    STOP_KEYS {
        en: "esc stop", zh: "esc 停止", tw: "esc 停止", ja: "esc 停止", ko: "esc 중지", de: "esc anhalten", fr: "esc arrêter",
    }
    WAITING_KEYS {
        en: "enter send when done · esc stop", zh: "enter 完成后发送 · esc 停止", tw: "enter 完成後傳送 · esc 停止", ja: "enter 完了後に送信 · esc 停止", ko: "enter 완료 후 보내기 · esc 중단", de: "enter danach senden · esc stoppen", fr: "enter envoyer ensuite · esc arrêter",
    }
    QUEUE_KEYS {
        en: "enter send now · ↑ edit · esc stop",
        zh: "enter 立即发送 · ↑ 编辑 · esc 停止",
        tw: "enter 立即傳送 · ↑ 編輯 · esc 停止",
        ja: "enter 今すぐ送信 · ↑ 編集 · esc 停止",
        ko: "enter 지금 보내기 · ↑ 편집 · esc 중단",
        de: "enter jetzt senden · ↑ bearbeiten · esc stoppen",
        fr: "enter envoyer maintenant · ↑ modifier · esc arrêter",
    }
    COMMAND_KEYS {
        en: "↑↓ move · enter run · tab complete · esc close",
        zh: "↑↓ 移动 · enter 运行 · tab 补全 · esc 关闭",
        tw: "↑↓ 移動 · enter 執行 · tab 補全 · esc 關閉",
        ja: "↑↓ 移動 · enter 実行 · tab 補完 · esc 閉じる",
        ko: "↑↓ 이동 · enter 실행 · tab 완성 · esc 닫기",
        de: "↑↓ bewegen · enter ausführen · tab ergänzen · esc schließen",
        fr: "↑↓ déplacer · enter exécuter · tab compléter · esc fermer",
    }
    CARD_KEYS {
        en: "↑↓ move · enter select · ctrl+o details · esc deny",
        zh: "↑↓ 移动 · enter 选择 · ctrl+o 详细信息 · esc 拒绝",
        tw: "↑↓ 移動 · enter 選擇 · ctrl+o 詳細資訊 · esc 拒絕",
        ja: "↑↓ 移動 · enter 選択 · ctrl+o 詳細 · esc 拒否",
        ko: "↑↓ 이동 · enter 선택 · ctrl+o 세부사항 · esc 거부",
        de: "↑↓ bewegen · enter auswählen · ctrl+o Details · esc ablehnen",
        fr: "↑↓ déplacer · enter sélectionner · ctrl+o détails · esc refuser",
    }
    MESSAGE_KEYS {
        en: "↑↓ move · enter edit · c copy · esc back",
        zh: "↑↓ 移动 · enter 编辑 · c 复制 · esc 返回",
        tw: "↑↓ 移動 · enter 編輯 · c 複製 · esc 返回",
        ja: "↑↓ 移動 · enter 編集 · c コピー · esc 戻る",
        ko: "↑↓ 이동 · enter 편집 · c 복사 · esc 뒤로",
        de: "↑↓ bewegen · enter bearbeiten · c kopieren · esc zurück",
        fr: "↑↓ déplacer · enter modifier · c copier · esc retour",
    }
    DETAIL_KEYS {
        en: "↑↓ move · enter open or close · c copy · esc back",
        zh: "↑↓ 移动 · enter 展开或收起 · c 复制 · esc 返回",
        tw: "↑↓ 移動 · enter 展開或收合 · c 複製 · esc 返回",
        ja: "↑↓ 移動 · enter 開閉 · c コピー · esc 戻る",
        ko: "↑↓ 이동 · enter 펼치기 또는 접기 · c 복사 · esc 뒤로",
        de: "↑↓ bewegen · enter auf- oder zuklappen · c kopieren · esc zurück",
        fr: "↑↓ déplacer · enter ouvrir ou fermer · c copier · esc retour",
    }
    READING_KEYS {
        en: "↑↓ move · c copy · / find · esc back",
        zh: "↑↓ 移动 · c 复制 · / 查找 · esc 返回",
        tw: "↑↓ 移動 · c 複製 · / 尋找 · esc 返回",
        ja: "↑↓ 移動 · c コピー · / 検索 · esc 戻る",
        ko: "↑↓ 이동 · c 복사 · / 찾기 · esc 뒤로",
        de: "↑↓ bewegen · c kopieren · / suchen · esc zurück",
        fr: "↑↓ déplacer · c copier · / rechercher · esc retour",
    }
    RECENT_KEYS {
        en: "↑↓ move · enter choose · esc back", zh: "↑↓ 移动 · enter 选择 · esc 返回", tw: "↑↓ 移動 · enter 選擇 · esc 返回", ja: "↑↓ 移動 · enter 選択 · esc 戻る", ko: "↑↓ 이동 · enter 선택 · esc 뒤로", de: "↑↓ bewegen · enter wählen · esc zurück", fr: "↑↓ déplacer · enter choisir · esc retour",
    }
    FIND_KEYS {
        en: "enter next · shift+enter previous · esc close",
        zh: "enter 下一个 · shift+enter 上一个 · esc 关闭",
        tw: "enter 下一個 · shift+enter 上一個 · esc 關閉",
        ja: "enter 次へ · shift+enter 前へ · esc 閉じる",
        ko: "enter 다음 · shift+enter 이전 · esc 닫기",
        de: "enter weiter · shift+enter zurück · esc schließen",
        fr: "enter suivant · shift+enter précédent · esc fermer",
    }
    SCROLL_KEYS {
        en: "↑↓ scroll · esc close", zh: "↑↓ 滚动 · esc 关闭", tw: "↑↓ 捲動 · esc 關閉", ja: "↑↓ スクロール · esc 閉じる", ko: "↑↓ 스크롤 · esc 닫기", de: "↑↓ blättern · esc schließen", fr: "↑↓ défiler · esc fermer",
    }
    CLOSE_KEYS {
        en: "esc close", zh: "esc 关闭", tw: "esc 關閉", ja: "esc 閉じる", ko: "esc 닫기", de: "esc schließen", fr: "esc fermer",
    }

    // ─── What was done ───
    NOTHING_YET {
        en: "No items", zh: "没有内容", tw: "沒有內容", ja: "項目なし", ko: "항목 없음", de: "Keine Einträge", fr: "Aucun élément",
    }
    TEXT_COPIED {
        en: "Copied", zh: "已复制", tw: "已複製", ja: "コピーしました", ko: "복사했습니다", de: "Kopiert", fr: "Copié",
    }
    FIND {
        en: "Find", zh: "查找", tw: "尋找", ja: "検索", ko: "찾기", de: "Suchen", fr: "Rechercher",
    }
    NOT_FOUND {
        en: "No results", zh: "没有结果", tw: "沒有結果", ja: "結果なし", ko: "결과 없음", de: "Keine Ergebnisse", fr: "Aucun résultat",
    }
    TITLE {
        en: "Title", zh: "标题", tw: "標題", ja: "タイトル", ko: "제목", de: "Titel", fr: "Titre",
    }
    EXPORTED {
        en: "Exported to {0}", zh: "已导出到 {0}", tw: "已匯出到 {0}", ja: "{0} に書き出しました", ko: "{0}(으)로 내보냄", de: "Exportiert nach {0}", fr: "Exporté vers {0}",
    }
    RENAMED {
        en: "Renamed", zh: "已重命名", tw: "已重新命名", ja: "名前を変更しました", ko: "이름 변경됨", de: "Umbenannt", fr: "Renommée",
    }
    SOUND_ON {
        en: "Sound on", zh: "提示音已打开", tw: "提示音已開啟", ja: "音: オン", ko: "소리 켬", de: "Ton ein", fr: "Son activé",
    }
    SOUND_OFF {
        en: "Sound off", zh: "提示音已关闭", tw: "提示音已關閉", ja: "音: オフ", ko: "소리 끔", de: "Ton aus", fr: "Son coupé",
    }
    LOOKING_UP {
        en: "Loading", zh: "正在加载", tw: "正在載入", ja: "読み込み中", ko: "로드 중", de: "Wird geladen", fr: "Chargement",
    }
    COME_BACK {
        en: "To resume this chat, run:", zh: "若要继续此对话，请运行：", tw: "若要繼續此對話，請執行：", ja: "このチャットを再開するには、次を実行します:", ko: "이 대화를 재개하려면 다음을 실행하세요:", de: "Um diesen Chat fortzusetzen, führen Sie Folgendes aus:", fr: "Pour reprendre cette conversation, exécutez :",
    }

    // ─── Earlier chats and messages ───
    EARLIER_MESSAGES {
        en: "Previous messages", zh: "以往的消息", tw: "以往的訊息", ja: "以前のメッセージ", ko: "이전 메시지", de: "Frühere Nachrichten", fr: "Messages précédents",
    }
    CHATS {
        en: "Chats", zh: "对话", tw: "對話", ja: "チャット", ko: "대화", de: "Chats", fr: "Conversations",
    }
    CHATS_KEYS {
        en: "↑↓ move · enter open · ctrl+d delete · esc cancel",
        zh: "↑↓ 移动 · enter 打开 · ctrl+d 删除 · esc 取消",
        tw: "↑↓ 移動 · enter 打開 · ctrl+d 刪除 · esc 取消",
        ja: "↑↓ 移動 · enter 開く · ctrl+d 削除 · esc キャンセル",
        ko: "↑↓ 이동 · enter 열기 · ctrl+d 삭제 · esc 취소",
        de: "↑↓ bewegen · enter öffnen · ctrl+d löschen · esc abbrechen",
        fr: "↑↓ déplacer · enter ouvrir · ctrl+d supprimer · esc annuler",
    }
    DELETE_CHAT {
        en: "Delete this chat?", zh: "删除此对话？", tw: "刪除此對話？", ja: "このチャットを削除しますか？", ko: "이 대화를 삭제할까요?", de: "Diesen Chat löschen?", fr: "Supprimer cette conversation ?",
    }
    CANNOT_UNDO {
        en: "You can’t undo this action.", zh: "此操作无法撤销。", tw: "此操作無法還原。", ja: "この操作は取り消せません。", ko: "이 작업은 실행 취소할 수 없습니다.", de: "Diese Aktion kann nicht widerrufen werden.", fr: "Cette action est irréversible.",
    }
    DELETE_KEYS {
        en: "enter delete · esc cancel", zh: "enter 删除 · esc 取消", tw: "enter 刪除 · esc 取消", ja: "enter 削除 · esc キャンセル", ko: "enter 삭제 · esc 취소", de: "enter löschen · esc abbrechen", fr: "enter supprimer · esc annuler",
    }
    RECENT {
        en: "Recent chats", zh: "最近的对话", tw: "最近的對話", ja: "最近のチャット", ko: "최근 대화", de: "Letzte Chats", fr: "Conversations récentes",
    }
    TYPE_TO_SEARCH {
        en: "Search", zh: "搜索", tw: "搜尋", ja: "検索", ko: "검색", de: "Suchen", fr: "Rechercher",
    }
    SEARCH_CHATS {
        en: "Search chats", zh: "搜索对话", tw: "搜尋對話", ja: "チャットを検索", ko: "대화 검색", de: "Chats durchsuchen", fr: "Chercher une conversation",
    }
    ANSWERING {
        en: "responding", zh: "正在回复", tw: "正在回覆", ja: "回答中", ko: "답변 중", de: "antwortet", fr: "réponse en cours",
    }
    WAS_NOT_ANSWERING {
        en: "This chat has no response in progress",
        zh: "此对话没有正在生成的回复",
        tw: "此對話沒有正在產生的回覆",
        ja: "このチャットに生成中の回答はありません",
        ko: "이 대화에 생성 중인 답변이 없습니다",
        de: "In diesem Chat wird keine Antwort erstellt",
        fr: "Aucune réponse en cours dans cette conversation",
    }
    DELETE_QUESTION {
        en: "Delete {0} chats? You can’t undo this action.",
        zh: "删除 {0} 个对话？此操作无法撤销。",
        tw: "刪除 {0} 個對話？此操作無法還原。",
        ja: "{0} 件のチャットを削除しますか？この操作は取り消せません。",
        ko: "대화 {0}개를 삭제할까요? 이 작업은 실행 취소할 수 없습니다.",
        de: "{0} Chats löschen? Diese Aktion kann nicht widerrufen werden.",
        fr: "Supprimer {0} conversations ? Cette action est irréversible.",
    }
    NOT_DELETED {
        en: "Nothing was deleted. To skip the confirmation, add --yes.",
        zh: "未删除任何内容。若要跳过确认，请添加 --yes。",
        tw: "未刪除任何內容。若要略過確認，請加上 --yes。",
        ja: "何も削除されていません。確認を省略するには --yes を追加します。",
        ko: "삭제된 항목이 없습니다. 확인을 건너뛰려면 --yes를 추가하세요.",
        de: "Nichts wurde gelöscht. Um die Rückfrage zu überspringen, fügen Sie --yes hinzu.",
        fr: "Rien n’a été supprimé. Pour ignorer la confirmation, ajoutez --yes.",
    }
    DELETED {
        en: "Chats deleted: {0}", zh: "已删除 {0} 个对话", tw: "已刪除 {0} 個對話", ja: "{0} 件のチャットを削除しました", ko: "대화 {0}개 삭제됨", de: "Gelöschte Chats: {0}", fr: "Conversations supprimées : {0}",
    }
    YOU {
        en: "You", zh: "你", tw: "你", ja: "あなた", ko: "나", de: "Sie", fr: "Vous",
    }

    // ─── Without a person ───
    RESUME_WHAT {
        en: "Choose a chat to resume with -r <id>, or use -c for the most recent one.",
        zh: "请使用 -r <ID> 指定要继续的对话，或使用 -c 继续最近的对话。",
        tw: "請使用 -r <ID> 指定要繼續的對話，或使用 -c 繼續最近的對話。",
        ja: "再開するチャットを -r <ID> で指定するか、-c で最近のチャットを再開してください。",
        ko: "-r <ID>로 재개할 대화를 지정하거나 -c로 최근 대화를 재개하세요.",
        de: "Wählen Sie mit -r <ID> einen Chat zum Fortsetzen oder mit -c den neuesten.",
        fr: "Choisissez la conversation à reprendre avec -r <ID>, ou utilisez -c pour la plus récente.",
    }
    WAIT_FOR_IT {
        en: "Deck is responding in the background. To get the response, run: deckclip chats wait {0}",
        zh: "Deck 正在后台回复。若要获取回复，请运行：deckclip chats wait {0}",
        tw: "Deck 正在背景回覆。若要取得回覆，請執行：deckclip chats wait {0}",
        ja: "Deck がバックグラウンドで回答中です。回答を取得するには、deckclip chats wait {0} を実行します。",
        ko: "Deck이 백그라운드에서 답변하는 중입니다. 답변을 받으려면 deckclip chats wait {0}을(를) 실행하세요.",
        de: "Deck antwortet im Hintergrund. Um die Antwort abzurufen, führen Sie Folgendes aus: deckclip chats wait {0}",
        fr: "Deck répond en arrière-plan. Pour obtenir la réponse, exécutez : deckclip chats wait {0}",
    }
    NOT_IN_A_PIPE {
        en: "Chats require a terminal. To ask a single question, use deckclip -p \"…\".",
        zh: "对话需要在终端中运行。若要单次提问，请使用 deckclip -p \"…\"。",
        tw: "對話需要在終端機中執行。若要單次提問，請使用 deckclip -p \"…\"。",
        ja: "チャットにはターミナルが必要です。1 回だけ質問するには deckclip -p \"…\" を使います。",
        ko: "대화에는 터미널이 필요합니다. 한 번만 질문하려면 deckclip -p \"…\"를 사용하세요.",
        de: "Chats erfordern ein Terminal. Für eine einzelne Frage verwenden Sie deckclip -p \"…\".",
        fr: "Les conversations nécessitent un terminal. Pour poser une seule question, utilisez deckclip -p \"…\".",
    }
}
