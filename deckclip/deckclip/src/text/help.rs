//! What `--help` says.

use super::texts;

texts! {
    ABOUT {
        en: "Use Deck’s clipboard history, AI, and scripts in the terminal.",
        zh: "在终端中使用 Deck 的剪贴板历史、AI 和脚本。",
        tw: "在終端機中使用 Deck 的剪貼板歷史、AI 和腳本。",
        ja: "Deck のクリップボード履歴、AI、スクリプトをターミナルで使用します。",
        ko: "터미널에서 Deck의 클립보드 기록, AI 및 스크립트를 사용합니다.",
        de: "Zwischenablageverlauf, KI und Skripte von Deck im Terminal verwenden.",
        fr: "Utiliser l’historique du presse-papiers, l’IA et les scripts de Deck dans le terminal.",
    }
    COMMANDS {
        en: "Commands", zh: "命令", tw: "指令", ja: "コマンド", ko: "명령", de: "Befehle", fr: "Commandes",
    }
    GENERAL {
        en: "General", zh: "通用", tw: "一般", ja: "全般", ko: "일반", de: "Allgemein", fr: "Général",
    }
    CHATTING {
        en: "Chat", zh: "对话", tw: "對話", ja: "チャット", ko: "대화", de: "Chat", fr: "Conversation",
    }
    USAGE {
        en: "Usage", zh: "用法", tw: "用法", ja: "使い方", ko: "사용법", de: "Aufruf", fr: "Utilisation",
    }
    ARGUMENTS {
        en: "Arguments", zh: "参数", tw: "參數", ja: "引数", ko: "인수", de: "Argumente", fr: "Arguments",
    }
    OPTIONS {
        en: "Options", zh: "选项", tw: "選項", ja: "オプション", ko: "옵션", de: "Optionen", fr: "Options",
    }
    EXAMPLES {
        en: "Examples:\n  deckclip                                       start a chat\n  deckclip -p \"Find my flight number\"            ask a question\n  git diff | deckclip -p \"Write a commit message\" --copy\n  deckclip search \"app:Safari invoice\" --json | jq\n  deckclip pick | pbcopy                         choose an item",
        zh: "示例：\n  deckclip                                       开始对话\n  deckclip -p \"查找我的航班号\"                    提问\n  git diff | deckclip -p \"撰写提交信息\" --copy\n  deckclip search \"app:Safari 发票\" --json | jq\n  deckclip pick | pbcopy                         选择一条记录",
        tw: "範例：\n  deckclip                                       開始對話\n  deckclip -p \"尋找我的航班號碼\"                  提問\n  git diff | deckclip -p \"撰寫提交訊息\" --copy\n  deckclip search \"app:Safari 發票\" --json | jq\n  deckclip pick | pbcopy                         選擇一則記錄",
        ja: "例:\n  deckclip                                       チャットを開始\n  deckclip -p \"フライト番号を検索\"                質問\n  git diff | deckclip -p \"コミットメッセージを作成\" --copy\n  deckclip search \"app:Safari 請求書\" --json | jq\n  deckclip pick | pbcopy                         項目を選択",
        ko: "예:\n  deckclip                                       대화 시작\n  deckclip -p \"항공편 번호 찾기\"                  질문\n  git diff | deckclip -p \"커밋 메시지 작성\" --copy\n  deckclip search \"app:Safari 청구서\" --json | jq\n  deckclip pick | pbcopy                         항목 선택",
        de: "Beispiele:\n  deckclip                                       Chat beginnen\n  deckclip -p \"Finde meine Flugnummer\"           Frage stellen\n  git diff | deckclip -p \"Schreib eine Commit-Nachricht\" --copy\n  deckclip search \"app:Safari Rechnung\" --json | jq\n  deckclip pick | pbcopy                         Eintrag auswählen",
        fr: "Exemples :\n  deckclip                                       commencer une conversation\n  deckclip -p \"Trouve mon numéro de vol\"         poser une question\n  git diff | deckclip -p \"Rédige un message de commit\" --copy\n  deckclip search \"app:Safari facture\" --json | jq\n  deckclip pick | pbcopy                         choisir un élément",
    }
    HELP {
        en: "Show help", zh: "显示帮助", tw: "顯示輔助說明", ja: "ヘルプを表示", ko: "도움말 보기", de: "Hilfe anzeigen", fr: "Afficher l’aide",
    }
    VERSION {
        en: "Show the version", zh: "显示版本", tw: "顯示版本", ja: "バージョンを表示", ko: "버전 보기", de: "Version anzeigen", fr: "Afficher la version",
    }
    JSON {
        en: "Print as JSON", zh: "以 JSON 格式输出", tw: "以 JSON 格式輸出", ja: "JSON で出力", ko: "JSON으로 출력", de: "Als JSON ausgeben", fr: "Afficher en JSON",
    }
    PROMPT {
        en: "Question to ask; starts a chat without -p",
        zh: "问题；不使用 -p 时开始对话",
        tw: "問題；不使用 -p 時開始對話",
        ja: "質問。-p なしではチャットを開始",
        ko: "질문. -p 없이 사용하면 대화 시작",
        de: "Frage; ohne -p beginnt ein Chat",
        fr: "Question ; sans -p, commence une conversation",
    }
    PRINT {
        en: "Print the response and exit; piped input is added to the question",
        zh: "输出回复并退出；管道输入会附加到问题",
        tw: "輸出回覆並結束；管線輸入會附加到問題",
        ja: "回答を出力して終了。パイプ入力は質問に追加",
        ko: "답변을 출력하고 종료. 파이프 입력은 질문에 추가됨",
        de: "Antwort ausgeben und beenden; Pipe-Eingaben werden an die Frage angehängt",
        fr: "Afficher la réponse et quitter ; l’entrée du tube est ajoutée à la question",
    }
    CONTINUE {
        en: "Resume the most recent chat", zh: "继续最近的对话", tw: "繼續最近的對話", ja: "最近のチャットを再開", ko: "최근 대화 재개", de: "Neuesten Chat fortsetzen", fr: "Reprendre la conversation la plus récente",
    }
    RESUME {
        en: "Resume a chat by ID, or choose one from a list",
        zh: "继续指定 ID 的对话，或从列表中选择",
        tw: "繼續指定 ID 的對話，或從列表中選擇",
        ja: "ID を指定してチャットを再開、またはリストから選択",
        ko: "ID로 대화를 재개하거나 목록에서 선택",
        de: "Chat per ID fortsetzen oder aus einer Liste wählen",
        fr: "Reprendre une conversation par ID ou la choisir dans une liste",
    }
    MODEL {
        en: "Model to use: ID or part of its name",
        zh: "要使用的模型：ID 或部分名称",
        tw: "要使用的模型：ID 或部分名稱",
        ja: "使用するモデル: ID または名前の一部",
        ko: "사용할 모델: ID 또는 이름의 일부",
        de: "Zu verwendendes Modell: ID oder Teil des Namens",
        fr: "Modèle à utiliser : ID ou partie du nom",
    }
    EFFORT {
        en: "Effort level: low, medium, high, and so on, or auto",
        zh: "思考强度：low、medium、high 等，或 auto",
        tw: "思考強度：low、medium、high 等，或 auto",
        ja: "思考レベル: low、medium、high など、または auto",
        ko: "추론 강도: low, medium, high 등 또는 auto",
        de: "Denkaufwand: low, medium, high usw. oder auto",
        fr: "Niveau de réflexion : low, medium, high, etc., ou auto",
    }
    PERMISSIONS {
        en: "Permissions for the AI", zh: "AI 的操作权限", tw: "AI 的操作權限", ja: "AI の操作の権限", ko: "AI 작업 권한", de: "Berechtigungen der KI", fr: "Autorisations de l’IA",
    }
    YES {
        en: "Allow all actions without asking",
        zh: "允许所有操作而不询问",
        tw: "允許所有操作而不詢問",
        ja: "確認せずにすべての操作を許可",
        ko: "묻지 않고 모든 작업 허용",
        de: "Alle Aktionen ohne Rückfrage erlauben",
        fr: "Autoriser toutes les actions sans demander",
    }
    TOOLS {
        en: "Tools the AI can use; leave empty for none",
        zh: "AI 可以使用的工具；留空则不使用工具",
        tw: "AI 可以使用的工具；留空則不使用工具",
        ja: "AI が使用できるツール。空の場合は使用しない",
        ko: "AI가 사용할 수 있는 도구. 비워 두면 사용 안 함",
        de: "Werkzeuge, die die KI verwenden kann; leer für keine",
        fr: "Outils que l’IA peut utiliser ; vide pour aucun",
    }
    SYSTEM {
        en: "Additional instructions for the AI",
        zh: "给 AI 的附加指令",
        tw: "給 AI 的附加指示",
        ja: "AI への追加の指示",
        ko: "AI에 대한 추가 지침",
        de: "Zusätzliche Anweisungen für die KI",
        fr: "Instructions supplémentaires pour l’IA",
    }
    CLIP {
        en: "Attach a clipboard item by ID, or @1 for the newest",
        zh: "附加指定 ID 的剪贴板记录；@1 为最新记录",
        tw: "附加指定 ID 的剪貼板記錄；@1 為最新記錄",
        ja: "ID を指定してクリップボード項目を添付。@1 は最新",
        ko: "ID로 클립보드 항목 첨부. @1은 최신 항목",
        de: "Zwischenablageobjekt per ID anhängen; @1 ist das neueste",
        fr: "Joindre un élément du presse-papiers par ID ; @1 pour le plus récent",
    }
    FILE {
        en: "Attach a file or folder: text, PDF, Word, or image",
        zh: "附加文件或文件夹：文本、PDF、Word 或图片",
        tw: "附加檔案或檔案夾：文字、PDF、Word 或圖片",
        ja: "ファイルやフォルダを添付: テキスト、PDF、Word、画像",
        ko: "파일 또는 폴더 첨부: 텍스트, PDF, Word 또는 이미지",
        de: "Datei oder Ordner anhängen: Text, PDF, Word oder Bild",
        fr: "Joindre un fichier ou un dossier : texte, PDF, Word ou image",
    }
    OUTPUT {
        en: "Output format; stream-json prints one event per line",
        zh: "输出格式；stream-json 每行输出一个事件",
        tw: "輸出格式；stream-json 每行輸出一個事件",
        ja: "出力形式。stream-json は 1 行に 1 イベントを出力",
        ko: "출력 포맷. stream-json은 한 줄에 이벤트 하나를 출력",
        de: "Ausgabeformat; stream-json gibt ein Ereignis pro Zeile aus",
        fr: "Format de sortie ; stream-json affiche un événement par ligne",
    }
    COPY_ANSWER {
        en: "Copy the response to the clipboard",
        zh: "将回复复制到剪贴板",
        tw: "將回覆複製到剪貼板",
        ja: "回答をクリップボードにコピー",
        ko: "답변을 클립보드에 복사",
        de: "Antwort in die Zwischenablage kopieren",
        fr: "Copier la réponse dans le presse-papiers",
    }
    SAVE_ANSWER {
        en: "Save the response to clipboard history",
        zh: "将回复保存到剪贴板历史",
        tw: "將回覆儲存到剪貼板歷史",
        ja: "回答をクリップボード履歴に保存",
        ko: "답변을 클립보드 기록에 저장",
        de: "Antwort im Zwischenablageverlauf sichern",
        fr: "Enregistrer la réponse dans l’historique du presse-papiers",
    }
    BACKGROUND {
        en: "Generate the response in the background and exit immediately",
        zh: "在后台生成回复并立即退出",
        tw: "在背景產生回覆並立即結束",
        ja: "バックグラウンドで回答を生成し、すぐに終了",
        ko: "백그라운드에서 답변을 생성하고 즉시 종료",
        de: "Antwort im Hintergrund erstellen und sofort beenden",
        fr: "Générer la réponse en arrière-plan et quitter immédiatement",
    }
    NOTIFY {
        en: "Send a notification when the response is complete",
        zh: "回复完成时发送通知",
        tw: "回覆完成時傳送通知",
        ja: "回答の完了時に通知を送信",
        ko: "답변이 완료되면 알림 보내기",
        de: "Mitteilung senden, wenn die Antwort fertig ist",
        fr: "Envoyer une notification lorsque la réponse est terminée",
    }
    QUIET {
        en: "Print only the response", zh: "仅输出回复", tw: "僅輸出回覆", ja: "回答のみを出力", ko: "답변만 출력", de: "Nur die Antwort ausgeben", fr: "Afficher uniquement la réponse",
    }
    BAD_CLIP_NAME {
        en: "use an item ID, or @1 for the newest item and @2 for the one before it",
        zh: "请使用记录 ID；@1 为最新记录，@2 为前一条记录",
        tw: "請使用記錄 ID；@1 為最新記錄，@2 為前一則記錄",
        ja: "項目の ID を使用してください。@1 は最新、@2 はその 1 つ前の項目です",
        ko: "항목 ID를 사용하세요. @1은 최신 항목, @2는 그 이전 항목입니다",
        de: "verwenden Sie eine Eintrags-ID oder @1 für den neuesten und @2 für den vorherigen Eintrag",
        fr: "utilisez l’ID d’un élément, ou @1 pour le plus récent et @2 pour le précédent",
    }

    CMD_LIST {
        en: "List recent clipboard items", zh: "列出最近的剪贴板记录", tw: "列出最近的剪貼板記錄", ja: "最近のクリップボード項目を一覧表示", ko: "최근 클립보드 항목 나열", de: "Neueste Zwischenablageobjekte auflisten", fr: "Lister les éléments récents du presse-papiers",
    }
    CMD_SEARCH {
        en: "Search clipboard history; supports rules such as app: and type:",
        zh: "搜索剪贴板历史；支持 app: 和 type: 等规则",
        tw: "搜尋剪貼板歷史；支援 app: 和 type: 等規則",
        ja: "クリップボード履歴を検索。app: や type: などのルールに対応",
        ko: "클립보드 기록 검색. app: 및 type: 등의 규칙 지원",
        de: "Zwischenablageverlauf durchsuchen; unterstützt Regeln wie app: und type:",
        fr: "Rechercher dans l’historique ; accepte des règles comme app: et type:",
    }
    CMD_GET {
        en: "Print the full content of an item",
        zh: "输出一条记录的完整内容",
        tw: "輸出一則記錄的完整內容",
        ja: "項目の全内容を出力",
        ko: "항목의 전체 내용 출력",
        de: "Gesamten Inhalt eines Eintrags ausgeben",
        fr: "Afficher le contenu complet d’un élément",
    }
    CMD_PICK {
        en: "Choose an item and print it", zh: "选择一条记录并输出", tw: "選擇一則記錄並輸出", ja: "項目を選択して出力", ko: "항목을 선택하고 출력", de: "Einen Eintrag auswählen und ausgeben", fr: "Choisir un élément et l’afficher",
    }
    CMD_COPY {
        en: "Copy an item to the clipboard", zh: "将一条记录复制到剪贴板", tw: "將一則記錄複製到剪貼板", ja: "項目をクリップボードにコピー", ko: "항목을 클립보드에 복사", de: "Einen Eintrag in die Zwischenablage kopieren", fr: "Copier un élément dans le presse-papiers",
    }
    CMD_WRITE {
        en: "Save text to clipboard history", zh: "将文本保存到剪贴板历史", tw: "將文字儲存到剪貼板歷史", ja: "テキストをクリップボード履歴に保存", ko: "텍스트를 클립보드 기록에 저장", de: "Text im Zwischenablageverlauf sichern", fr: "Enregistrer du texte dans l’historique du presse-papiers",
    }
    CMD_READ {
        en: "Print the newest item", zh: "输出最新记录", tw: "輸出最新記錄", ja: "最新の項目を出力", ko: "최신 항목 출력", de: "Neuesten Eintrag ausgeben", fr: "Afficher l’élément le plus récent",
    }
    CMD_WATCH {
        en: "Print new items as they’re copied",
        zh: "持续输出新复制的内容",
        tw: "持續輸出新複製的內容",
        ja: "コピーした項目を順次出力",
        ko: "새로 복사하는 항목을 계속 출력",
        de: "Neue Einträge beim Kopieren ausgeben",
        fr: "Afficher les nouveaux éléments à mesure qu’ils sont copiés",
    }
    CMD_TAG {
        en: "Set the tag or title of items", zh: "设置记录的标签或标题", tw: "設定記錄的標籤或標題", ja: "項目のタグやタイトルを設定", ko: "항목의 태그 또는 제목 설정", de: "Tag oder Titel von Einträgen festlegen", fr: "Définir le tag ou le titre d’éléments",
    }
    CMD_TAGS {
        en: "List tags", zh: "列出标签", tw: "列出標籤", ja: "タグを一覧表示", ko: "태그 나열", de: "Tags auflisten", fr: "Lister les tags",
    }
    CMD_DELETE {
        en: "Delete items", zh: "删除记录", tw: "刪除記錄", ja: "項目を削除", ko: "항목 삭제", de: "Einträge löschen", fr: "Supprimer des éléments",
    }
    CMD_PASTE {
        en: "Paste an item from the panel into the active app",
        zh: "将面板中的一条记录粘贴到当前 App",
        tw: "將面板中的一則記錄貼到目前的 App",
        ja: "パネルの項目を使用中のアプリにペースト",
        ko: "패널의 항목을 현재 앱에 붙여넣기",
        de: "Eintrag aus dem Panel in die aktive App einsetzen",
        fr: "Coller un élément du panneau dans l’app active",
    }
    CMD_TRANSFORM {
        en: "Convert text with a built-in transform or script plugin",
        zh: "使用内置转换或脚本插件转换文本",
        tw: "使用內建轉換或腳本外掛轉換文字",
        ja: "内蔵の変換またはスクリプトプラグインでテキストを変換",
        ko: "내장 변환 또는 스크립트 플러그인으로 텍스트 변환",
        de: "Text mit einer integrierten Umwandlung oder einem Skript-Plug-in umwandeln",
        fr: "Convertir du texte avec une transformation intégrée ou un plug-in de script",
    }
    CMD_PANEL {
        en: "Show or hide the Deck panel", zh: "显示或隐藏 Deck 面板", tw: "顯示或隱藏 Deck 面板", ja: "Deck パネルを表示または非表示", ko: "Deck 패널 보기 또는 가리기", de: "Deck-Panel ein- oder ausblenden", fr: "Afficher ou masquer le panneau de Deck",
    }
    CMD_PANEL_TOGGLE {
        en: "Show the panel, or hide it if it’s open",
        zh: "显示面板；已打开时将其隐藏",
        tw: "顯示面板；已打開時將其隱藏",
        ja: "パネルを表示。開いている場合は非表示",
        ko: "패널 보기. 열려 있으면 가리기",
        de: "Panel einblenden oder, falls geöffnet, ausblenden",
        fr: "Afficher le panneau, ou le masquer s’il est ouvert",
    }
    CMD_CHAT {
        en: "Start an AI chat; same as running deckclip",
        zh: "开始 AI 对话；与运行 deckclip 相同",
        tw: "開始 AI 對話；與執行 deckclip 相同",
        ja: "AI チャットを開始。deckclip の実行と同じ",
        ko: "AI 대화 시작. deckclip을 실행하는 것과 같음",
        de: "KI-Chat beginnen; wie deckclip allein",
        fr: "Commencer une conversation avec l’IA ; comme deckclip seul",
    }
    CMD_CHATS {
        en: "Manage AI chats", zh: "管理 AI 对话", tw: "管理 AI 對話", ja: "AI チャットを管理", ko: "AI 대화 관리", de: "KI-Chats verwalten", fr: "Gérer les conversations avec l’IA",
    }
    CMD_CHATS_LIST {
        en: "List chats", zh: "列出对话", tw: "列出對話", ja: "チャットを一覧表示", ko: "대화 나열", de: "Chats auflisten", fr: "Lister les conversations",
    }
    CMD_CHATS_SHOW {
        en: "Print a chat", zh: "输出对话内容", tw: "輸出對話內容", ja: "チャットを出力", ko: "대화 출력", de: "Chat ausgeben", fr: "Afficher une conversation",
    }
    CMD_CHATS_WAIT {
        en: "Wait for a background response and print it",
        zh: "等待后台回复并输出",
        tw: "等待背景回覆並輸出",
        ja: "バックグラウンドの回答を待って出力",
        ko: "백그라운드 답변을 기다렸다가 출력",
        de: "Auf eine Antwort im Hintergrund warten und sie ausgeben",
        fr: "Attendre une réponse en arrière-plan et l’afficher",
    }
    CMD_CHATS_STOP {
        en: "Stop the response in progress", zh: "停止正在生成的回复", tw: "停止正在產生的回覆", ja: "生成中の回答を停止", ko: "생성 중인 답변 중단", de: "Laufende Antwort stoppen", fr: "Arrêter la réponse en cours",
    }
    CMD_CHATS_RENAME {
        en: "Rename a chat",
        zh: "重命名对话",
        tw: "重新命名對話",
        ja: "チャットの名前を変更",
        ko: "대화 이름 변경",
        de: "Einen Chat umbenennen",
        fr: "Renommer une conversation",
    }
    CMD_CHATS_DELETE {
        en: "Delete chats",
        zh: "删除对话",
        tw: "刪除對話",
        ja: "チャットを削除",
        ko: "대화 삭제",
        de: "Chats löschen",
        fr: "Supprimer des conversations",
    }
    CMD_LOGIN {
        en: "Connect an AI subscription, API key, or local model",
        zh: "连接 AI 订阅、API 密钥或本地模型",
        tw: "連接 AI 訂閱、API 金鑰或本機模型",
        ja: "AI サブスクリプション、API キー、ローカルモデルを接続",
        ko: "AI 구독, API 키 또는 로컬 모델 연결",
        de: "KI-Abo, API-Schlüssel oder lokales Modell verbinden",
        fr: "Connecter un abonnement IA, une clé API ou un modèle local",
    }
    CMD_LOGOUT {
        en: "Remove an AI account", zh: "移除 AI 账户", tw: "移除 AI 帳號", ja: "AI アカウントを削除", ko: "AI 계정 제거", de: "KI-Konto entfernen", fr: "Supprimer un compte IA",
    }
    CMD_MODEL {
        en: "Show or change the model", zh: "显示或更改模型", tw: "顯示或更改模型", ja: "モデルを表示または変更", ko: "모델 보기 또는 변경", de: "Modell anzeigen oder ändern", fr: "Afficher ou changer le modèle",
    }
    CMD_USAGE {
        en: "Show subscription usage", zh: "显示订阅用量", tw: "顯示訂閱用量", ja: "サブスクリプションの使用量を表示", ko: "구독 사용량 보기", de: "Abo-Nutzung anzeigen", fr: "Afficher l’utilisation des abonnements",
    }
    CMD_AI {
        en: "AI commands from earlier versions",
        zh: "旧版本的 AI 命令",
        tw: "舊版本的 AI 指令",
        ja: "以前のバージョンの AI コマンド",
        ko: "이전 버전의 AI 명령어",
        de: "KI-Befehle früherer Versionen",
        fr: "Commandes IA des versions précédentes",
    }
    CMD_AI_RUN {
        en: "Run a prompt", zh: "运行提示词", tw: "執行提示詞", ja: "プロンプトを実行", ko: "프롬프트 실행", de: "Prompt ausführen", fr: "Exécuter un prompt",
    }
    CMD_AI_SEARCH {
        en: "Search history with AI", zh: "使用 AI 搜索历史", tw: "使用 AI 搜尋歷史", ja: "AI で履歴を検索", ko: "AI로 기록 검색", de: "Verlauf mit KI durchsuchen", fr: "Rechercher dans l’historique avec l’IA",
    }
    CMD_AI_TRANSFORM {
        en: "Rewrite text with AI", zh: "使用 AI 改写文本", tw: "使用 AI 改寫文字", ja: "AI でテキストを書き直す", ko: "AI로 텍스트 다시 쓰기", de: "Text mit KI umschreiben", fr: "Réécrire du texte avec l’IA",
    }
    CMD_MCP {
        en: "Connect Deck to AI apps that support MCP",
        zh: "将 Deck 连接到支持 MCP 的 AI App",
        tw: "將 Deck 連接到支援 MCP 的 AI App",
        ja: "MCP 対応の AI アプリに Deck を接続",
        ko: "MCP를 지원하는 AI 앱에 Deck 연결",
        de: "Deck mit KI-Apps verbinden, die MCP unterstützen",
        fr: "Connecter Deck aux apps d’IA compatibles avec MCP",
    }
    CMD_MCP_SERVE {
        en: "Run the MCP server over standard input and output",
        zh: "通过标准输入和输出运行 MCP 服务器",
        tw: "透過標準輸入和輸出執行 MCP 伺服器",
        ja: "標準入出力で MCP サーバを実行",
        ko: "표준 입출력으로 MCP 서버 실행",
        de: "MCP-Server über Standardein- und -ausgabe ausführen",
        fr: "Exécuter le serveur MCP sur l’entrée et la sortie standard",
    }
    CMD_MCP_AGENT {
        en: "Run the MCP server used by Deck chats",
        zh: "运行 Deck 对话使用的 MCP 服务器",
        tw: "執行 Deck 對話使用的 MCP 伺服器",
        ja: "Deck のチャットが使用する MCP サーバを実行",
        ko: "Deck 대화에서 사용하는 MCP 서버 실행",
        de: "Von Deck-Chats verwendeten MCP-Server ausführen",
        fr: "Exécuter le serveur MCP utilisé par les conversations de Deck",
    }
    CMD_MCP_TOOLS {
        en: "List tools and their parameters", zh: "列出工具及其参数", tw: "列出工具及其參數", ja: "ツールとパラメータを一覧表示", ko: "도구와 매개변수 나열", de: "Werkzeuge und ihre Parameter auflisten", fr: "Lister les outils et leurs paramètres",
    }
    CMD_MCP_DOCTOR {
        en: "Check the connection and app configurations",
        zh: "检查连接和 App 配置",
        tw: "檢查連線和 App 設定",
        ja: "接続とアプリの構成を確認",
        ko: "연결 및 앱 구성 확인",
        de: "Verbindung und App-Konfigurationen prüfen",
        fr: "Vérifier la connexion et la configuration des apps",
    }
    CMD_MCP_CLEANUP {
        en: "Stop unused MCP servers", zh: "停止未使用的 MCP 服务器", tw: "停止未使用的 MCP 伺服器", ja: "使用されていない MCP サーバを停止", ko: "사용하지 않는 MCP 서버 중단", de: "Nicht verwendete MCP-Server stoppen", fr: "Arrêter les serveurs MCP inutilisés",
    }
    CMD_MCP_SETUP {
        en: "Print or write an app’s configuration",
        zh: "输出或写入 App 配置",
        tw: "輸出或寫入 App 設定",
        ja: "アプリの構成を出力または書き込む",
        ko: "앱 구성 출력 또는 쓰기",
        de: "App-Konfiguration ausgeben oder schreiben",
        fr: "Afficher ou écrire la configuration d’une app",
    }
    CMD_COMPLETION {
        en: "Print a shell completion script", zh: "输出 shell 补全脚本", tw: "輸出 shell 補全腳本", ja: "シェル補完スクリプトを出力", ko: "셸 자동 완성 스크립트 출력", de: "Skript zur Shell-Vervollständigung ausgeben", fr: "Afficher un script de complétion pour le shell",
    }
    CMD_HEALTH {
        en: "Check the connection to Deck", zh: "检查与 Deck 的连接", tw: "檢查與 Deck 的連線", ja: "Deck との接続を確認", ko: "Deck 연결 확인", de: "Verbindung zu Deck prüfen", fr: "Vérifier la connexion à Deck",
    }
    CMD_VERSION {
        en: "Show the version",
        zh: "显示版本",
        tw: "顯示版本",
        ja: "バージョンを表示",
        ko: "버전 표시",
        de: "Version anzeigen",
        fr: "Afficher la version",
    }
    CMD_HELP {
        en: "Show help for a command", zh: "显示命令的帮助", tw: "顯示指令的輔助說明", ja: "コマンドのヘルプを表示", ko: "명령어 도움말 보기", de: "Hilfe zu einem Befehl anzeigen", fr: "Afficher l’aide d’une commande",
    }

    LIMIT {
        en: "Maximum number of results", zh: "结果的最大数量", tw: "結果的最大數量", ja: "結果の最大数", ko: "최대 결과 수", de: "Maximale Anzahl von Ergebnissen", fr: "Nombre maximal de résultats",
    }
    TEMPLATE {
        en: "Format of each item: {id} {type} {app} {time} {date} {title} {text} {line}",
        zh: "每条记录的格式：{id} {type} {app} {time} {date} {title} {text} {line}",
        tw: "每則記錄的格式：{id} {type} {app} {time} {date} {title} {text} {line}",
        ja: "各項目の形式: {id} {type} {app} {time} {date} {title} {text} {line}",
        ko: "각 항목의 포맷: {id} {type} {app} {time} {date} {title} {text} {line}",
        de: "Format jedes Eintrags: {id} {type} {app} {time} {date} {title} {text} {line}",
        fr: "Format de chaque élément : {id} {type} {app} {time} {date} {title} {text} {line}",
    }
    NUL {
        en: "Print full content separated by NUL characters, for xargs -0",
        zh: "输出以 NUL 字符分隔的完整内容，用于 xargs -0",
        tw: "輸出以 NUL 字元分隔的完整內容，用於 xargs -0",
        ja: "全内容を NUL 文字区切りで出力（xargs -0 用）",
        ko: "전체 내용을 NUL 문자로 구분하여 출력(xargs -0용)",
        de: "Gesamten Inhalt durch NUL-Zeichen getrennt ausgeben, für xargs -0",
        fr: "Afficher le contenu complet séparé par des caractères NUL, pour xargs -0",
    }
    FILTER_TYPE {
        en: "Filter by type: text, url, code, image, file, color, lan",
        zh: "按类型过滤：text、url、code、image、file、color、lan",
        tw: "依類型過濾：text、url、code、image、file、color、lan",
        ja: "種類で絞り込む: text、url、code、image、file、color、lan",
        ko: "유형으로 필터링: text, url, code, image, file, color, lan",
        de: "Nach Typ filtern: text, url, code, image, file, color, lan",
        fr: "Filtrer par type : text, url, code, image, file, color, lan",
    }
    FILTER_APP {
        en: "Filter by source app", zh: "按来源 App 过滤", tw: "依來源 App 過濾", ja: "コピー元のアプリで絞り込む", ko: "출처 앱으로 필터링", de: "Nach Quell-App filtern", fr: "Filtrer par app d’origine",
    }
    FILTER_DATE {
        en: "Filter by date: today, yesterday, 7d, 2026-12-01",
        zh: "按日期过滤：today、yesterday、7d、2026-12-01",
        tw: "依日期過濾：today、yesterday、7d、2026-12-01",
        ja: "日付で絞り込む: today、yesterday、7d、2026-12-01",
        ko: "날짜로 필터링: today, yesterday, 7d, 2026-12-01",
        de: "Nach Datum filtern: today, yesterday, 7d, 2026-12-01",
        fr: "Filtrer par date : today, yesterday, 7d, 2026-12-01",
    }
    FILTER_LANG {
        en: "Filter by programming language", zh: "按编程语言过滤", tw: "依程式語言過濾", ja: "プログラミング言語で絞り込む", ko: "프로그래밍 언어로 필터링", de: "Nach Programmiersprache filtern", fr: "Filtrer par langage de programmation",
    }
    BEFORE {
        en: "List items older than this one", zh: "列出早于此记录的内容", tw: "列出早於此記錄的內容", ja: "この項目より古い項目を一覧表示", ko: "이 항목보다 오래된 항목 나열", de: "Ältere Einträge als diesen auflisten", fr: "Lister les éléments plus anciens que celui-ci",
    }
    QUERY {
        en: "Search terms", zh: "搜索词", tw: "搜尋詞", ja: "検索語句", ko: "검색어", de: "Suchbegriffe", fr: "Termes de recherche",
    }
    SEARCH_MODE {
        en: "Search mode; semantic searches by meaning",
        zh: "搜索模式；semantic 按含义搜索",
        tw: "搜尋模式；semantic 依含義搜尋",
        ja: "検索モード。semantic は意味で検索",
        ko: "검색 모드. semantic은 의미로 검색",
        de: "Suchmodus; semantic sucht nach Bedeutung",
        fr: "Mode de recherche ; semantic recherche par le sens",
    }
    CLIP_NAME {
        en: "Item ID, or @1 for the newest and @2 for the one before it",
        zh: "记录 ID；@1 为最新记录，@2 为前一条记录",
        tw: "記錄 ID；@1 為最新記錄，@2 為前一則記錄",
        ja: "項目の ID。@1 は最新、@2 はその 1 つ前",
        ko: "항목 ID. @1은 최신 항목, @2는 그 이전 항목",
        de: "Eintrags-ID oder @1 für den neuesten und @2 für den vorherigen",
        fr: "ID de l’élément, ou @1 pour le plus récent et @2 pour le précédent",
    }
    CLIP_NAMES {
        en: "One or more item IDs, or @1 for the newest",
        zh: "一个或多个记录 ID；@1 为最新记录",
        tw: "一個或多個記錄 ID；@1 為最新記錄",
        ja: "1 つ以上の項目の ID。@1 は最新",
        ko: "하나 이상의 항목 ID. @1은 최신 항목",
        de: "Eine oder mehrere Eintrags-IDs oder @1 für den neuesten",
        fr: "Un ou plusieurs ID d’éléments, ou @1 pour le plus récent",
    }
    SAVE_TO {
        en: "Save to a file", zh: "保存到文件", tw: "儲存到檔案", ja: "ファイルに保存", ko: "파일로 저장", de: "In einer Datei sichern", fr: "Enregistrer dans un fichier",
    }
    PICK_QUERY {
        en: "Initial search terms", zh: "初始搜索词", tw: "初始搜尋詞", ja: "最初の検索語句", ko: "초기 검색어", de: "Anfängliche Suchbegriffe", fr: "Termes de recherche initiaux",
    }
    PICK_COPY {
        en: "Copy the item instead of printing it",
        zh: "复制记录，不输出",
        tw: "複製記錄，不輸出",
        ja: "出力せずに項目をコピー",
        ko: "출력하지 않고 항목 복사",
        de: "Eintrag kopieren, statt ihn auszugeben",
        fr: "Copier l’élément au lieu de l’afficher",
    }
    PLAIN {
        en: "Without formatting",
        zh: "纯文本，不带格式",
        tw: "純文字，不帶格式",
        ja: "書式なし",
        ko: "서식 없이",
        de: "Ohne Formatierung",
        fr: "Sans mise en forme",
    }
    WRITE_TEXT {
        en: "Text to save; reads standard input if omitted",
        zh: "要保存的文本；省略时从标准输入读取",
        tw: "要儲存的文字；省略時從標準輸入讀取",
        ja: "保存するテキスト。省略時は標準入力から読み取る",
        ko: "저장할 텍스트. 생략하면 표준 입력에서 읽음",
        de: "Zu sichernder Text; ohne Angabe wird die Standardeingabe gelesen",
        fr: "Texte à enregistrer ; lu sur l’entrée standard si omis",
    }
    TAG_NAME {
        en: "Tag name; created if it doesn’t exist",
        zh: "标签名称；不存在时创建",
        tw: "標籤名稱；不存在時建立",
        ja: "タグ名。ない場合は作成",
        ko: "태그 이름. 없으면 생성",
        de: "Tag-Name; wird bei Bedarf erstellt",
        fr: "Nom du tag ; créé s’il n’existe pas",
    }
    CLIP_TITLE {
        en: "Item title", zh: "记录标题", tw: "記錄標題", ja: "項目のタイトル", ko: "항목 제목", de: "Titel des Eintrags", fr: "Titre de l’élément",
    }
    WRITE_COPY {
        en: "Also copy to the clipboard", zh: "同时复制到剪贴板", tw: "同時複製到剪貼板", ja: "クリップボードにもコピー", ko: "클립보드에도 복사", de: "Auch in die Zwischenablage kopieren", fr: "Copier aussi dans le presse-papiers",
    }
    RAW {
        en: "Don’t apply smart rules", zh: "不应用智能规则", tw: "不套用智慧型規則", ja: "スマートルールを適用しない", ko: "스마트 규칙을 적용하지 않음", de: "Smart-Regeln nicht anwenden", fr: "Ne pas appliquer les règles intelligentes",
    }
    DELETE_YES {
        en: "Delete without asking", zh: "删除而不询问", tw: "刪除而不詢問", ja: "確認せずに削除", ko: "묻지 않고 삭제", de: "Ohne Rückfrage löschen", fr: "Supprimer sans demander",
    }
    PASTE_INDEX {
        en: "Item number in the panel, 1 to 9",
        zh: "记录在面板中的编号，1 至 9",
        tw: "記錄在面板中的編號，1 至 9",
        ja: "パネル内の項目番号（1〜9）",
        ko: "패널의 항목 번호(1~9)",
        de: "Nummer des Eintrags im Panel, 1 bis 9",
        fr: "Numéro de l’élément dans le panneau, de 1 à 9",
    }
    PASTE_TARGET {
        en: "App to paste into", zh: "要粘贴到的 App", tw: "要貼上的 App", ja: "ペースト先のアプリ", ko: "붙여넣을 앱", de: "App, in die eingesetzt wird", fr: "App dans laquelle coller",
    }
    TRANSFORM_NAME {
        en: "Transform or plugin name; lists all if omitted",
        zh: "转换或插件的名称；省略时列出全部",
        tw: "轉換或外掛的名稱；省略時列出全部",
        ja: "変換またはプラグインの名前。省略時はすべて一覧表示",
        ko: "변환 또는 플러그인 이름. 생략하면 모두 나열",
        de: "Name der Umwandlung oder des Plug-ins; ohne Angabe werden alle aufgelistet",
        fr: "Nom de la transformation ou du plug-in ; liste tout si omis",
    }
    TRANSFORM_TEXT {
        en: "Text to convert; reads standard input if omitted",
        zh: "要转换的文本；省略时从标准输入读取",
        tw: "要轉換的文字；省略時從標準輸入讀取",
        ja: "変換するテキスト。省略時は標準入力から読み取る",
        ko: "변환할 텍스트. 생략하면 표준 입력에서 읽음",
        de: "Umzuwandelnder Text; ohne Angabe wird die Standardeingabe gelesen",
        fr: "Texte à convertir ; lu sur l’entrée standard si omis",
    }
    CHATS_QUERY {
        en: "Search terms", zh: "搜索词", tw: "搜尋詞", ja: "検索語句", ko: "검색어", de: "Suchbegriffe", fr: "Termes de recherche",
    }
    CHAT_NAME {
        en: "Chat ID or its first characters, or last for the most recent",
        zh: "对话 ID 或其开头部分；last 为最近的对话",
        tw: "對話 ID 或其開頭部分；last 為最近的對話",
        ja: "チャット ID またはその先頭部分。last は最近のチャット",
        ko: "대화 ID 또는 앞부분. last는 최근 대화",
        de: "Chat-ID oder deren Anfang; last für den neuesten Chat",
        fr: "ID de la conversation ou son début ; last pour la plus récente",
    }
    CHAT_TITLE {
        en: "New title", zh: "新标题", tw: "新標題", ja: "新しいタイトル", ko: "새로운 제목", de: "Neuer Titel", fr: "Nouveau titre",
    }
    ACCOUNT {
        en: "Account: claude, chatgpt, cursor, gemini, anthropic, openai, openrouter, compatible, or local",
        zh: "账户：claude、chatgpt、cursor、gemini、anthropic、openai、openrouter、compatible 或 local",
        tw: "帳號：claude、chatgpt、cursor、gemini、anthropic、openai、openrouter、compatible 或 local",
        ja: "アカウント: claude、chatgpt、cursor、gemini、anthropic、openai、openrouter、compatible、local",
        ko: "계정: claude, chatgpt, cursor, gemini, anthropic, openai, openrouter, compatible 또는 local",
        de: "Konto: claude, chatgpt, cursor, gemini, anthropic, openai, openrouter, compatible oder local",
        fr: "Compte : claude, chatgpt, cursor, gemini, anthropic, openai, openrouter, compatible ou local",
    }
    KEY_FROM_STDIN {
        en: "Read the API key from standard input",
        zh: "从标准输入读取 API 密钥",
        tw: "從標準輸入讀取 API 金鑰",
        ja: "標準入力から API キーを読み取る",
        ko: "표준 입력에서 API 키 읽기",
        de: "API-Schlüssel von der Standardeingabe lesen",
        fr: "Lire la clé API sur l’entrée standard",
    }
    BASE_URL {
        en: "API or local server address", zh: "API 或本地服务器的地址", tw: "API 或本機伺服器的位址", ja: "API またはローカルサーバのアドレス", ko: "API 또는 로컬 서버 주소", de: "Adresse der API oder des lokalen Servers", fr: "Adresse de l’API ou du serveur local",
    }
    LOCAL_CLIENT {
        en: "Local server: ollama, lmStudio, or openAICompatible",
        zh: "本地服务器：ollama、lmStudio 或 openAICompatible",
        tw: "本機伺服器：ollama、lmStudio 或 openAICompatible",
        ja: "ローカルサーバ: ollama、lmStudio、openAICompatible",
        ko: "로컬 서버: ollama, lmStudio 또는 openAICompatible",
        de: "Lokaler Server: ollama, lmStudio oder openAICompatible",
        fr: "Serveur local : ollama, lmStudio ou openAICompatible",
    }
    LOGIN_STATUS {
        en: "Show account status", zh: "显示账户状态", tw: "顯示帳號狀態", ja: "アカウントの状況を表示", ko: "계정 상태 보기", de: "Kontostatus anzeigen", fr: "Afficher l’état des comptes",
    }
    MODEL_NAME {
        en: "Model ID or part of its name, or default for the account’s latest model",
        zh: "模型 ID 或部分名称；default 为账户的最新模型",
        tw: "模型 ID 或部分名稱；default 為帳號的最新模型",
        ja: "モデル ID または名前の一部。default はアカウントの最新モデル",
        ko: "모델 ID 또는 이름의 일부. default는 계정의 최신 모델",
        de: "Modell-ID oder Teil des Namens; default für das neueste Modell des Kontos",
        fr: "ID du modèle ou partie du nom ; default pour le dernier modèle du compte",
    }
    MODEL_LIST {
        en: "List available models", zh: "列出可用模型", tw: "列出可用模型", ja: "使用できるモデルを一覧表示", ko: "사용 가능한 모델 나열", de: "Verfügbare Modelle auflisten", fr: "Lister les modèles disponibles",
    }
    AI_TEXT {
        en: "Text to rewrite; reads standard input if omitted",
        zh: "要改写的文本；省略时从标准输入读取",
        tw: "要改寫的文字；省略時從標準輸入讀取",
        ja: "書き直すテキスト。省略時は標準入力から読み取る",
        ko: "다시 쓸 텍스트. 생략하면 표준 입력에서 읽음",
        de: "Umzuschreibender Text; ohne Angabe wird die Standardeingabe gelesen",
        fr: "Texte à réécrire ; lu sur l’entrée standard si omis",
    }
    MCP_CLIENT {
        en: "App to configure", zh: "要配置的 App", tw: "要設定的 App", ja: "構成するアプリ", ko: "구성할 앱", de: "Zu konfigurierende App", fr: "App à configurer",
    }
    MCP_WRITE {
        en: "Write to the app’s configuration file",
        zh: "写入 App 的配置文件",
        tw: "寫入 App 的設定檔",
        ja: "アプリの構成ファイルに書き込む",
        ko: "앱의 구성 파일에 쓰기",
        de: "In die Konfigurationsdatei der App schreiben",
        fr: "Écrire dans le fichier de configuration de l’app",
    }
    MCP_PATH {
        en: "Path to the configuration file", zh: "配置文件的路径", tw: "設定檔的路徑", ja: "構成ファイルのパス", ko: "구성 파일의 경로", de: "Pfad der Konfigurationsdatei", fr: "Chemin du fichier de configuration",
    }
    MCP_COMMAND {
        en: "Command that starts deckclip", zh: "启动 deckclip 的命令", tw: "啟動 deckclip 的指令", ja: "deckclip を起動するコマンド", ko: "deckclip을 시작하는 명령어", de: "Befehl zum Starten von deckclip", fr: "Commande qui lance deckclip",
    }
    MCP_IDLE_HOURS {
        en: "Stop servers running longer than this many hours",
        zh: "停止运行超过此小时数的服务器",
        tw: "停止執行超過此小時數的伺服器",
        ja: "この時間数を超えて実行中のサーバを停止",
        ko: "이 시간 이상 실행된 서버 중단",
        de: "Server stoppen, die länger als diese Anzahl Stunden laufen",
        fr: "Arrêter les serveurs actifs depuis plus de ce nombre d’heures",
    }
    MCP_DRY_RUN {
        en: "Show processes without stopping them",
        zh: "显示进程而不停止",
        tw: "顯示程序而不停止",
        ja: "停止せずにプロセスを表示",
        ko: "중단하지 않고 프로세스 보기",
        de: "Prozesse anzeigen, ohne sie zu stoppen",
        fr: "Afficher les processus sans les arrêter",
    }
}
