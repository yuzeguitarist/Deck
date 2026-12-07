//! Texts of the MCP command, its setup and the tools it offers.

use super::texts;

texts! {
    HEALTH_OK {
        en: "ok — Deck App connected",
        zh: "ok — Deck App 连接正常",
        tw: "ok — Deck App 連線正常",
        ja: "ok — Deck App 接続正常",
        ko: "ok — Deck App 연결됨",
        de: "ok — Deck App verbunden",
        fr: "ok — Deck App connecté",
    }
    COMMON_NOT_FOUND {
        en: "Not found",
        zh: "未找到",
        tw: "未找到",
        ja: "見つかりません",
        ko: "찾을 수 없음",
        de: "Nicht gefunden",
        fr: "Introuvable",
    }
    STATUS_PRESENT {
        en: "Present",
        zh: "存在",
        tw: "存在",
        ja: "存在",
        ko: "존재",
        de: "Vorhanden",
        fr: "Présent",
    }
    STATUS_MISSING {
        en: "Missing",
        zh: "缺失",
        tw: "缺失",
        ja: "欠落",
        ko: "없음",
        de: "Fehlt",
        fr: "Absent",
    }
    CLIENT_CLAUDE_DESKTOP {
        en: "Claude Desktop",
        zh: "Claude Desktop",
        tw: "Claude Desktop",
        ja: "Claude Desktop",
        ko: "Claude Desktop",
        de: "Claude Desktop",
        fr: "Claude Desktop",
    }
    CLIENT_CURSOR {
        en: "Cursor",
        zh: "Cursor",
        tw: "Cursor",
        ja: "Cursor",
        ko: "Cursor",
        de: "Cursor",
        fr: "Cursor",
    }
    CLIENT_CODEX {
        en: "Codex",
        zh: "Codex",
        tw: "Codex",
        ja: "Codex",
        ko: "Codex",
        de: "Codex",
        fr: "Codex",
    }
    CLIENT_OPENCODE {
        en: "OpenCode",
        zh: "OpenCode",
        tw: "OpenCode",
        ja: "OpenCode",
        ko: "OpenCode",
        de: "OpenCode",
        fr: "OpenCode",
    }
    SERVER_INSTRUCTIONS {
        en: "Use these tools to read, write, search, and transform the local Deck clipboard through the Deck app running on this machine, and to discover, inspect, and run installed script plugins.",
        zh: "使用这些工具，通过这台机器上运行中的 Deck App 读取、写入、搜索并 AI 处理本地 Deck 剪贴板，也可以发现、读取并运行已安装的脚本插件。",
        tw: "使用這些工具，透過這台機器上執行中的 Deck App 讀取、寫入、搜尋並 AI 處理本地 Deck 剪貼板，也可以發現、讀取並執行已安裝的腳本外掛。",
        ja: "このマシンで動作している Deck App を通じて、ローカルの Deck クリップボードを読み取り、書き込み、検索し、AI で変換し、インストール済みスクリプトプラグインの検出、確認、実行も行うためにこれらのツールを使います。",
        ko: "이 컴퓨터에서 실행 중인 Deck App을 통해 로컬 Deck 클립보드를 읽고, 쓰고, 검색하고, AI로 변환하며 설치된 스크립트 플러그인을 찾고, 검토하고, 실행하려면 이 도구들을 사용하세요.",
        de: "Verwenden Sie diese Tools, um die lokale Deck-Zwischenablage über die auf diesem Rechner laufende Deck App zu lesen, zu schreiben, zu durchsuchen und mit KI zu verarbeiten sowie installierte Skript-Plugins zu finden, zu prüfen und auszuführen.",
        fr: "Utilisez ces outils pour lire, écrire, rechercher et transformer le presse-papiers local de Deck via Deck App exécutée sur cette machine, ainsi que pour découvrir, inspecter et exécuter les plugins de script installés.",
    }
    TOOLS_LABEL_READ_ONLY {
        en: "Read-only",
        zh: "只读",
        tw: "唯讀",
        ja: "読み取り専用",
        ko: "읽기 전용",
        de: "Schreibgeschützt",
        fr: "Lecture seule ",
    }
    TOOLS_FOOTER {
        en: "Run deckclip mcp to auto-detect and configure installed clients, or use deckclip mcp setup --client <client> for scripted output.",
        zh: "运行 deckclip mcp 可自动检测并配置已安装客户端；如需脚本化输出，使用 deckclip mcp setup --client <client>。",
        tw: "執行 deckclip mcp 可自動偵測並設定已安裝客戶端；如需腳本化輸出，可用 deckclip mcp setup --client <client>。",
        ja: "deckclip mcp を実行すると、インストール済みクライアントを自動検出して設定できます。スクリプト向けの出力が必要な場合は deckclip mcp setup --client <client> を使ってください。",
        ko: "deckclip mcp 를 실행하면 설치된 클라이언트를 자동으로 감지하고 설정할 수 있습니다. 스크립트용 출력이 필요하면 deckclip mcp setup --client <client> 를 사용하세요.",
        de: "Führen Sie deckclip mcp aus, um installierte Clients automatisch zu erkennen und zu konfigurieren, oder verwenden Sie deckclip mcp setup --client <client> für skriptbare Ausgabe.",
        fr: "Exécutez deckclip mcp pour détecter et configurer automatiquement les clients installés, ou utilisez deckclip mcp setup --client <client> pour une sortie scriptable.",
    }
    TOOL_HEALTH_TITLE {
        en: "Check Deck Health",
        zh: "检查 Deck 连接状态",
        tw: "檢查 Deck 連線狀態",
        ja: "Deck の接続を確認",
        ko: "Deck 연결 확인",
        de: "Verbindung zu Deck prüfen",
        fr: "Vérifier la connexion à Deck",
    }
    TOOLS_HEALTH_DESCRIPTION {
        en: "Check whether the Deck App is reachable and return the health result.",
        zh: "检查 Deck App 是否可用，并返回健康检查结果。",
        tw: "檢查 Deck App 是否可用，並返回健康檢查結果。",
        ja: "Deck App に接続できるか確認し、結果を返します。",
        ko: "Deck 앱에 연결할 수 있는지 확인하고 결과를 돌려줍니다.",
        de: "Prüft, ob die Deck-App erreichbar ist, und gibt das Ergebnis zurück.",
        fr: "Vérifie que l’app Deck est joignable et renvoie le résultat.",
    }
    TOOLS_HEALTH_INPUT {
        en: "No parameters",
        zh: "无参数",
        tw: "無參數",
        ja: "パラメータなし",
        ko: "매개변수 없음",
        de: "Keine Parameter",
        fr: "Aucun paramètre",
    }
    TOOL_READ_LATEST_TITLE {
        en: "Read Latest Clipboard",
        zh: "读取最新剪贴板",
        tw: "讀取最新剪貼板",
        ja: "最新のクリップボードを読む",
        ko: "최신 클립보드 읽기",
        de: "Neueste Zwischenablage lesen",
        fr: "Lire le dernier élément du presse-papiers",
    }
    TOOLS_READ_LATEST_DESCRIPTION {
        en: "Read the latest clipboard item stored in Deck, including item_id, type, app_name, timestamp, and other metadata.",
        zh: "读取 Deck 中最新的剪贴板项，并返回 item_id、type、app_name、timestamp 等元数据。",
        tw: "讀取 Deck 中最新的剪貼板項目，並返回 item_id、type、app_name、timestamp 等元資料。",
        ja: "Deck に保存されている最新のクリップボード項目を item_id、type、app_name、timestamp などのメタデータ付きで読み取ります。",
        ko: "Deck에 저장된 최신 클립보드 항목을 item_id, type, app_name, timestamp 등 메타데이터와 함께 읽습니다.",
        de: "Den neuesten in Deck gespeicherten Zwischenablageeintrag mit item_id, Typ, App-Name, Zeitstempel und weiteren Metadaten lesen.",
        fr: "Lire le dernier élément du presse-papiers enregistré dans Deck avec item_id, type, app_name, timestamp et autres métadonnées.",
    }
    TOOLS_READ_LATEST_INPUT {
        en: "No parameters",
        zh: "无参数",
        tw: "無參數",
        ja: "パラメータなし",
        ko: "매개변수 없음",
        de: "Keine Parameter",
        fr: "Aucun paramètre",
    }
    TOOL_LIST_ITEMS_TITLE {
        en: "List Clipboard Items",
        zh: "列出剪贴板项",
        tw: "列出剪貼板項目",
        ja: "クリップボード項目を一覧",
        ko: "클립보드 항목 목록",
        de: "Zwischenablageeinträge auflisten",
        fr: "Lister les éléments du presse-papiers",
    }
    TOOLS_LIST_ITEMS_DESCRIPTION {
        en: "Browse recent Deck clipboard records and return structured items.",
        zh: "浏览最近若干条 Deck 剪贴板记录，返回结构化 items。",
        tw: "瀏覽最近若干條 Deck 剪貼板記錄，返回結構化 items。",
        ja: "最近の Deck クリップボード履歴を参照し、構造化された items を返します。",
        ko: "최근 Deck 클립보드 기록을 살펴보고 구조화된 items를 반환합니다.",
        de: "Aktuelle Deck-Zwischenablageeinträge durchsuchen und strukturierte items zurückgeben.",
        fr: "Parcourir les enregistrements récents du presse-papiers Deck et retourner des items structurés.",
    }
    TOOLS_LIST_ITEMS_INPUT {
        en: "limit?, before?",
        zh: "limit?, before?",
        tw: "limit?, before?",
        ja: "limit?, before?",
        ko: "limit?, before?",
        de: "limit?, before?",
        fr: "limit?, before?",
    }
    TOOL_WRITE_TEXT_TITLE {
        en: "Write Clipboard Text",
        zh: "写入剪贴板文本",
        tw: "寫入剪貼板文字",
        ja: "クリップボードへテキストを書き込む",
        ko: "클립보드 텍스트 쓰기",
        de: "Zwischenablage-Text schreiben",
        fr: "Écrire du texte dans le presse-papiers",
    }
    TOOLS_WRITE_TEXT_DESCRIPTION {
        en: "Write text into Deck's clipboard history.",
        zh: "把文本写入 Deck 剪贴板历史。",
        tw: "把文字寫入 Deck 剪貼板歷史。",
        ja: "Deck のクリップボード履歴にテキストを書き込みます。",
        ko: "텍스트를 Deck 클립보드 기록에 씁니다.",
        de: "Text in den Deck-Zwischenablageverlauf schreiben.",
        fr: "Écrire du texte dans l'historique du presse-papiers Deck.",
    }
    TOOLS_WRITE_TEXT_INPUT {
        en: "text, tag?, tag_id?, title?, copy?, raw?",
        zh: "text, tag?, tag_id?, title?, copy?, raw?",
        tw: "text, tag?, tag_id?, title?, copy?, raw?",
        ja: "text, tag?, tag_id?, title?, copy?, raw?",
        ko: "text, tag?, tag_id?, title?, copy?, raw?",
        de: "text, tag?, tag_id?, title?, copy?, raw?",
        fr: "text, tag?, tag_id?, title?, copy?, raw?",
    }
    TOOL_SEARCH_ITEMS_TITLE {
        en: "Search Clipboard Items",
        zh: "搜索剪贴板项",
        tw: "搜尋剪貼板項目",
        ja: "クリップボード項目を検索",
        ko: "클립보드 항목 검색",
        de: "Zwischenablageeinträge suchen",
        fr: "Rechercher des éléments du presse-papiers",
    }
    TOOLS_SEARCH_ITEMS_DESCRIPTION {
        en: "Search Deck clipboard history and return structured items for further processing.",
        zh: "结构化搜索 Deck 剪贴板历史，返回可继续处理的 items。",
        tw: "結構化搜尋 Deck 剪貼板歷史，返回可繼續處理的 items。",
        ja: "Deck のクリップボード履歴を構造化検索し、後続処理できる items を返します。",
        ko: "Deck 클립보드 기록을 구조화 검색하고 계속 처리할 수 있는 items를 반환합니다.",
        de: "Den Deck-Zwischenablageverlauf strukturiert durchsuchen und weiterverwendbare items zurückgeben.",
        fr: "Rechercher dans l'historique du presse-papiers Deck et retourner des items structurés réutilisables.",
    }
    TOOLS_SEARCH_ITEMS_INPUT {
        en: "query, mode?, limit?",
        zh: "query, mode?, limit?",
        tw: "query, mode?, limit?",
        ja: "query, mode?, limit?",
        ko: "query, mode?, limit?",
        de: "query, mode?, limit?",
        fr: "query, mode?, limit?",
    }
    TOOL_SEARCH_HISTORY_TITLE {
        en: "Search Clipboard History",
        zh: "搜索剪贴板历史",
        tw: "搜尋剪貼板歷史",
        ja: "クリップボード履歴を検索",
        ko: "클립보드 기록 검색",
        de: "Zwischenablageverlauf durchsuchen",
        fr: "Rechercher dans l'historique du presse-papiers",
    }
    TOOLS_SEARCH_HISTORY_DESCRIPTION {
        en: "Search clipboard history semantically with Deck AI.",
        zh: "通过 Deck AI 语义搜索剪贴板历史。",
        tw: "透過 Deck AI 語義搜尋剪貼板歷史。",
        ja: "Deck AI でクリップボード履歴を意味検索します。",
        ko: "Deck AI로 클립보드 기록을 의미 기반으로 검색합니다.",
        de: "Den Zwischenablageverlauf semantisch mit Deck AI durchsuchen.",
        fr: "Rechercher sémantiquement dans l'historique du presse-papiers avec Deck AI.",
    }
    TOOLS_SEARCH_HISTORY_INPUT {
        en: "query, mode?, limit?",
        zh: "query, mode?, limit?",
        tw: "query, mode?, limit?",
        ja: "query, mode?, limit?",
        ko: "query, mode?, limit?",
        de: "query, mode?, limit?",
        fr: "query, mode?, limit?",
    }
    TOOL_TRANSFORM_TEXT_TITLE {
        en: "Transform Clipboard Text",
        zh: "转换剪贴板文本",
        tw: "轉換剪貼板文字",
        ja: "クリップボードのテキストを変換",
        ko: "클립보드 텍스트 변환",
        de: "Zwischenablage-Text umwandeln",
        fr: "Transformer le texte du presse-papiers",
    }
    TOOLS_TRANSFORM_TEXT_DESCRIPTION {
        en: "Transform text with Deck AI. If text is omitted, Deck reads the latest clipboard text first.",
        zh: "使用 Deck AI 转换文本；省略 text 时会读取最新剪贴板文本。",
        tw: "使用 Deck AI 轉換文字；省略 text 時會先讀取最新剪貼板文字。",
        ja: "Deck AI でテキストを変換します。text を省略すると、まず最新のクリップボードテキストを読み取ります。",
        ko: "Deck AI로 텍스트를 변환합니다. text를 생략하면 먼저 최신 클립보드 텍스트를 읽습니다.",
        de: "Text mit Deck AI umwandeln. Wenn text fehlt, wird zuerst der neueste Zwischenablagetext gelesen.",
        fr: "Transformer du texte avec Deck AI. Si text est omis, Deck lit d'abord le dernier texte du presse-papiers.",
    }
    TOOLS_TRANSFORM_TEXT_INPUT {
        en: "prompt, text?, plugin?",
        zh: "prompt, text?, plugin?",
        tw: "prompt, text?, plugin?",
        ja: "prompt, text?, plugin?",
        ko: "prompt, text?, plugin?",
        de: "prompt, text?, plugin?",
        fr: "prompt, text?, plugin?",
    }
    TOOL_LIST_SCRIPT_PLUGINS_TITLE {
        en: "List Script Plugins",
        zh: "列出脚本插件",
        tw: "列出腳本外掛",
        ja: "スクリプトプラグインを一覧",
        ko: "스크립트 플러그인 목록",
        de: "Skript-Plugins auflisten",
        fr: "Lister les plugins de script",
    }
    TOOLS_LIST_SCRIPT_PLUGINS_DESCRIPTION {
        en: "List available Deck script plugins so external agents can discover automation capabilities.",
        zh: "列出 Deck 里可用的脚本插件，让外部 Agent 知道有哪些自动化能力。",
        tw: "列出 Deck 裡可用的腳本外掛，讓外部 Agent 知道有哪些自動化能力。",
        ja: "外部エージェントが自動化機能を把握できるよう、利用可能な Deck スクリプトプラグインを一覧表示します。",
        ko: "외부 에이전트가 자동화 기능을 알 수 있도록 사용 가능한 Deck 스크립트 플러그인을 나열합니다.",
        de: "Verfügbare Deck-Skript-Plugins auflisten, damit externe Agenten Automatisierungsfunktionen erkennen können.",
        fr: "Lister les plugins de script Deck disponibles afin que les agents externes découvrent les automatisations.",
    }
    TOOLS_LIST_SCRIPT_PLUGINS_INPUT {
        en: "query?, limit?",
        zh: "query?, limit?",
        tw: "query?, limit?",
        ja: "query?, limit?",
        ko: "query?, limit?",
        de: "query?, limit?",
        fr: "query?, limit?",
    }
    TOOL_READ_SCRIPT_PLUGIN_TITLE {
        en: "Read Script Plugin",
        zh: "读取脚本插件",
        tw: "讀取腳本外掛",
        ja: "スクリプトプラグインを読む",
        ko: "스크립트 플러그인 읽기",
        de: "Skript-Plugin lesen",
        fr: "Lire un plugin de script",
    }
    TOOLS_READ_SCRIPT_PLUGIN_DESCRIPTION {
        en: "Read a plugin manifest and primary file contents for understanding, analysis, or review.",
        zh: "读取某个插件的 manifest 和主要文件内容，用于理解、分析或审查插件。",
        tw: "讀取某個外掛的 manifest 和主要檔案內容，用於理解、分析或審查外掛。",
        ja: "理解、分析、レビューのために、プラグインの manifest と主要ファイルを読み取ります。",
        ko: "이해, 분석 또는 검토를 위해 플러그인의 manifest와 주요 파일 내용을 읽습니다.",
        de: "Manifest und wichtigste Dateien eines Plugins zum Verstehen, Analysieren oder Prüfen lesen.",
        fr: "Lire le manifest et les principaux fichiers d'un plugin pour le comprendre, l'analyser ou l'auditer.",
    }
    TOOLS_READ_SCRIPT_PLUGIN_INPUT {
        en: "plugin_id",
        zh: "plugin_id",
        tw: "plugin_id",
        ja: "plugin_id",
        ko: "plugin_id",
        de: "plugin_id",
        fr: "plugin_id",
    }
    TOOL_RUN_SCRIPT_TRANSFORM_TITLE {
        en: "Run Script Transform",
        zh: "运行脚本转换",
        tw: "執行腳本轉換",
        ja: "スクリプト変換を実行",
        ko: "스크립트 변환 실행",
        de: "Skript-Transformation ausführen",
        fr: "Exécuter une transformation de script",
    }
    TOOLS_RUN_SCRIPT_TRANSFORM_DESCRIPTION {
        en: "Run a script plugin to transform, clean, format, or template text. Unauthorized network plugins are refused.",
        zh: "运行脚本插件，对文本做固定转换、清洗、格式化或模板处理。未授权的网络插件会被拒绝执行。",
        tw: "執行腳本外掛，對文字做固定轉換、清理、格式化或範本處理。未授權的網路外掛會被拒絕執行。",
        ja: "スクリプトプラグインでテキストを変換、整形、クリーンアップ、テンプレート処理します。未承認のネットワークプラグインは拒否されます。",
        ko: "스크립트 플러그인을 실행해 텍스트를 변환, 정리, 서식화 또는 템플릿 처리합니다. 승인되지 않은 네트워크 플러그인은 거부됩니다.",
        de: "Ein Skript-Plugin zum Umwandeln, Bereinigen, Formatieren oder Vorlagen-Verarbeiten von Text ausführen. Nicht autorisierte Netzwerk-Plugins werden abgelehnt.",
        fr: "Exécuter un plugin de script pour transformer, nettoyer, formater ou appliquer un modèle au texte. Les plugins réseau non autorisés sont refusés.",
    }
    TOOLS_RUN_SCRIPT_TRANSFORM_INPUT {
        en: "plugin_id, input",
        zh: "plugin_id, input",
        tw: "plugin_id, input",
        ja: "plugin_id, input",
        ko: "plugin_id, input",
        de: "plugin_id, input",
        fr: "plugin_id, input",
    }
    TOOL_READ_ITEM_TITLE {
        en: "Read a Clipboard Item", zh: "读取一条剪贴板记录", tw: "讀取一則剪貼板記錄", ja: "項目を読む", ko: "항목 읽기", de: "Eintrag lesen", fr: "Lire un élément",
    }
    TOOLS_READ_ITEM_DESCRIPTION {
        en: "Read the whole text of one clipboard item. Lists and searches shorten long texts.",
        zh: "读取一条剪贴板记录的完整文本。列表和搜索结果里的长文本会被截短。",
        tw: "讀取一則剪貼板記錄的完整文字。列表和搜尋結果裡的長文字會被截短。",
        ja: "項目 1 件の全文を読みます。一覧と検索では長いテキストが短縮されます。",
        ko: "항목 하나의 전체 텍스트를 읽습니다. 목록과 검색에서는 긴 텍스트가 줄어듭니다.",
        de: "Liest den ganzen Text eines Eintrags. Listen und Suchen kürzen lange Texte.",
        fr: "Lit le texte complet d’un élément. Les listes et recherches abrègent les textes longs.",
    }
    TOOLS_READ_ITEM_INPUT {
        en: "item_id", zh: "item_id", tw: "item_id", ja: "item_id", ko: "item_id", de: "item_id", fr: "item_id",
    }
    TOOL_COPY_ITEM_TITLE {
        en: "Copy a Clipboard Item", zh: "复制一条剪贴板记录", tw: "複製一則剪貼板記錄", ja: "項目をコピー", ko: "항목 복사", de: "Eintrag kopieren", fr: "Copier un élément",
    }
    TOOLS_COPY_ITEM_DESCRIPTION {
        en: "Put an item from the history back on the system clipboard, ready to paste.",
        zh: "把历史里的一条记录放回系统剪贴板，可以直接粘贴。",
        tw: "把歷史裡的一則記錄放回系統剪貼板，可以直接貼上。",
        ja: "履歴の項目をシステムのクリップボードに戻し、すぐペーストできるようにします。",
        ko: "기록의 항목을 시스템 클립보드로 되돌려 바로 붙여넣을 수 있게 합니다.",
        de: "Legt einen Eintrag aus dem Verlauf wieder in die Zwischenablage, bereit zum Einsetzen.",
        fr: "Remet un élément de l’historique dans le presse-papiers, prêt à coller.",
    }
    TOOLS_COPY_ITEM_INPUT {
        en: "item_id, plain?", zh: "item_id, plain?", tw: "item_id, plain?", ja: "item_id, plain?", ko: "item_id, plain?", de: "item_id, plain?", fr: "item_id, plain?",
    }
    TOOL_UPDATE_ITEMS_TITLE {
        en: "Tag or Title Clipboard Items", zh: "整理剪贴板记录", tw: "整理剪貼板記錄", ja: "項目にタグやタイトルを付ける", ko: "항목에 태그나 제목 붙이기", de: "Einträge ordnen", fr: "Étiqueter des éléments",
    }
    TOOLS_UPDATE_ITEMS_DESCRIPTION {
        en: "Give items of the history a tag or a title.",
        zh: "给历史里的记录加标签或标题。",
        tw: "為歷史裡的記錄加上標籤或標題。",
        ja: "履歴の項目にタグやタイトルを付けます。",
        ko: "기록의 항목에 태그나 제목을 붙입니다.",
        de: "Gibt Einträgen des Verlaufs einen Tag oder Titel.",
        fr: "Donne une étiquette ou un titre à des éléments de l’historique.",
    }
    TOOLS_UPDATE_ITEMS_INPUT {
        en: "item_ids, tag?, title?", zh: "item_ids, tag?, title?", tw: "item_ids, tag?, title?", ja: "item_ids, tag?, title?", ko: "item_ids, tag?, title?", de: "item_ids, tag?, title?", fr: "item_ids, tag?, title?",
    }
    TOOL_LIST_TAGS_TITLE {
        en: "List Tags", zh: "列出标签", tw: "列出標籤", ja: "タグの一覧", ko: "태그 나열", de: "Tags auflisten", fr: "Lister les étiquettes",
    }
    TOOLS_LIST_TAGS_DESCRIPTION {
        en: "List the tags items can have.", zh: "列出可用的标签。", tw: "列出可用的標籤。", ja: "使えるタグを一覧表示します。", ko: "쓸 수 있는 태그를 나열합니다.", de: "Listet die Tags auf, die Einträge haben können.", fr: "Liste les étiquettes disponibles.",
    }
    TOOLS_LIST_TAGS_INPUT {
        en: "No parameters",
        zh: "无参数",
        tw: "無參數",
        ja: "パラメータなし",
        ko: "매개변수 없음",
        de: "Keine Parameter",
        fr: "Aucun paramètre",
    }
    TOOL_LIST_TRANSFORMS_TITLE {
        en: "List Text Transforms", zh: "列出文本转换", tw: "列出文字轉換", ja: "テキスト変換の一覧", ko: "텍스트 변환 나열", de: "Textumwandlungen auflisten", fr: "Lister les transformations",
    }
    TOOLS_LIST_TRANSFORMS_DESCRIPTION {
        en: "List Deck's built-in text transforms, such as formatting JSON or decoding Base64.",
        zh: "列出 Deck 内置的文本转换，例如格式化 JSON、解码 Base64。",
        tw: "列出 Deck 內建的文字轉換，例如格式化 JSON、解碼 Base64。",
        ja: "JSON の整形や Base64 のデコードなど、Deck 内蔵のテキスト変換を一覧表示します。",
        ko: "JSON 정리, Base64 디코딩 등 Deck에 내장된 텍스트 변환을 나열합니다.",
        de: "Listet die eingebauten Textumwandlungen auf, etwa JSON formatieren oder Base64 dekodieren.",
        fr: "Liste les transformations intégrées de Deck, comme formater du JSON ou décoder du Base64.",
    }
    TOOLS_LIST_TRANSFORMS_INPUT {
        en: "No parameters",
        zh: "无参数",
        tw: "無參數",
        ja: "パラメータなし",
        ko: "매개변수 없음",
        de: "Keine Parameter",
        fr: "Aucun paramètre",
    }
    TOOL_RUN_TRANSFORM_TITLE {
        en: "Run a Text Transform", zh: "运行文本转换", tw: "執行文字轉換", ja: "テキストを変換", ko: "텍스트 변환 실행", de: "Text umwandeln", fr: "Transformer du texte",
    }
    TOOLS_RUN_TRANSFORM_DESCRIPTION {
        en: "Convert text with one of Deck's built-in transforms. It runs on this Mac, without AI.",
        zh: "用 Deck 内置的转换处理文本，在本机完成，不经过 AI。",
        tw: "用 Deck 內建的轉換處理文字，在本機完成，不經過 AI。",
        ja: "Deck 内蔵の変換でテキストを変換します。この Mac 上で動き、AI は使いません。",
        ko: "Deck에 내장된 변환으로 텍스트를 바꿉니다. AI 없이 이 Mac에서 실행됩니다.",
        de: "Wandelt Text mit einer eingebauten Umwandlung um, auf diesem Mac und ohne KI.",
        fr: "Convertit du texte avec une transformation intégrée, sur ce Mac et sans IA.",
    }
    TOOLS_RUN_TRANSFORM_INPUT {
        en: "transform, input", zh: "transform, input", tw: "transform, input", ja: "transform, input", ko: "transform, input", de: "transform, input", fr: "transform, input",
    }
    DOCTOR_SECTION_BRIDGE {
        en: "Bridge command",
        zh: "Bridge 命令",
        tw: "Bridge 命令",
        ja: "Bridge コマンド",
        ko: "브리지 명령",
        de: "Bridge-Befehl",
        fr: "Commande du bridge",
    }
    DOCTOR_SECTION_SERVICE {
        en: "Deck local service",
        zh: "Deck 本地服务",
        tw: "Deck 本地服務",
        ja: "Deck ローカルサービス",
        ko: "Deck 로컬 서비스",
        de: "Lokaler Deck-Dienst",
        fr: "Service local Deck",
    }
    DOCTOR_SECTION_PROCESSES {
        en: "Running MCP serve processes",
        zh: "运行中的 MCP serve 进程",
        tw: "執行中的 MCP serve 程序",
        ja: "実行中の MCP serve プロセス",
        ko: "실행 중인 MCP serve 프로세스",
        de: "Laufende MCP-serve-Prozesse",
        fr: "Processus MCP serve en cours",
    }
    DOCTOR_SECTION_TARGETS {
        en: "Default client config paths",
        zh: "客户端默认配置路径",
        tw: "客戶端預設設定路徑",
        ja: "クライアント既定の設定パス",
        ko: "클라이언트 기본 설정 경로",
        de: "Standardpfade der Client-Konfiguration",
        fr: "Chemins de configuration par défaut des clients",
    }
    DOCTOR_LABEL_RECOMMENDED_COMMAND {
        en: "Recommended command:",
        zh: "推荐命令:",
        tw: "推薦命令:",
        ja: "推奨コマンド:",
        ko: "권장 명령:",
        de: "Empfohlener Befehl:",
        fr: "Commande recommandée :",
    }
    DOCTOR_LABEL_COMMAND_IN_PATH {
        en: "deckclip in PATH:",
        zh: "PATH 中的 deckclip:",
        tw: "PATH 中的 deckclip:",
        ja: "PATH 上の deckclip:",
        ko: "PATH의 deckclip:",
        de: "deckclip in PATH:",
        fr: "deckclip dans PATH :",
    }
    DOCTOR_LABEL_CURRENT_EXECUTABLE {
        en: "Current executable:",
        zh: "当前可执行文件:",
        tw: "目前可執行檔:",
        ja: "現在の実行ファイル:",
        ko: "현재 실행 파일:",
        de: "Aktuelle ausführbare Datei:",
        fr: "Exécutable actuel :",
    }
    DOCTOR_LABEL_SOCKET_PATH {
        en: "Socket path:",
        zh: "Socket 路径:",
        tw: "Socket 路徑:",
        ja: "Socket パス:",
        ko: "Socket 경로:",
        de: "Socket-Pfad:",
        fr: "Chemin du socket :",
    }
    DOCTOR_LABEL_TOKEN_PATH {
        en: "Token path:",
        zh: "Token 路径:",
        tw: "Token 路徑:",
        ja: "Token パス:",
        ko: "Token 경로:",
        de: "Token-Pfad:",
        fr: "Chemin du token :",
    }
    DOCTOR_LABEL_ELAPSED {
        en: "elapsed",
        zh: "运行时间",
        tw: "執行時間",
        ja: "経過時間",
        ko: "실행 시간",
        de: "Laufzeit",
        fr: "durée",
    }
    DOCTOR_PROCESS_NONE {
        en: "No running deckclip mcp serve processes were found",
        zh: "未发现运行中的 deckclip mcp serve 进程",
        tw: "未發現執行中的 deckclip mcp serve 程序",
        ja: "実行中の deckclip mcp serve プロセスはありません",
        ko: "실행 중인 deckclip mcp serve 프로세스가 없습니다",
        de: "Kein laufender deckclip-mcp-serve-Prozess gefunden",
        fr: "Aucun processus deckclip mcp serve en cours",
    }
    DOCTOR_TARGET_FILE_MISSING {
        en: "Config file is missing",
        zh: "配置文件不存在",
        tw: "設定檔不存在",
        ja: "設定ファイルがありません",
        ko: "설정 파일이 없습니다",
        de: "Konfigurationsdatei fehlt",
        fr: "Fichier de configuration absent",
    }
    DOCTOR_TARGET_NOT_CONFIGURED {
        en: "Config file exists, but no deck MCP entry was found",
        zh: "配置文件存在，但未检测到 deck MCP 配置",
        tw: "設定檔存在，但未檢測到 deck MCP 設定",
        ja: "設定ファイルはありますが、deck の MCP 設定が見つかりません",
        ko: "설정 파일은 있지만 deck MCP 항목이 없습니다",
        de: "Konfigurationsdatei vorhanden, aber ohne deck-MCP-Eintrag",
        fr: "Le fichier de configuration existe, mais sans entrée MCP deck",
    }
    DOCTOR_TARGET_CONFIGURED {
        en: "Detected deck MCP configuration",
        zh: "已检测到 deck MCP 配置",
        tw: "已檢測到 deck MCP 設定",
        ja: "deck の MCP 設定が見つかりました",
        ko: "deck MCP 설정을 찾았습니다",
        de: "deck-MCP-Konfiguration gefunden",
        fr: "Configuration MCP deck trouvée",
    }
    DOCTOR_TARGET_INVALID_JSON {
        en: "Config file is not valid JSON: {0}",
        zh: "配置文件不是有效 JSON: {0}",
        tw: "設定檔不是有效 JSON: {0}",
        ja: "設定ファイルが正しい JSON ではありません: {0}",
        ko: "설정 파일이 올바른 JSON이 아닙니다: {0}",
        de: "Konfigurationsdatei ist kein gültiges JSON: {0}",
        fr: "Le fichier de configuration n’est pas un JSON valide : {0}",
    }
    DOCTOR_TARGET_READ_FAILED {
        en: "Failed to read config file: {0}",
        zh: "读取配置文件失败: {0}",
        tw: "讀取設定檔失敗: {0}",
        ja: "設定ファイルを読み込めません: {0}",
        ko: "설정 파일을 읽을 수 없습니다: {0}",
        de: "Konfigurationsdatei konnte nicht gelesen werden: {0}",
        fr: "Impossible de lire le fichier de configuration : {0}",
    }
    CLEANUP_PROCESS_SKIPPED_CURRENT {
        en: "Skipped current process",
        zh: "跳过当前进程",
        tw: "跳過目前程序",
        ja: "このプロセスはスキップ",
        ko: "현재 프로세스는 건너뜀",
        de: "Aktueller Prozess übersprungen",
        fr: "Processus actuel ignoré",
    }
    CLEANUP_PROCESS_SKIPPED_TOO_YOUNG {
        en: "Skipped: below threshold",
        zh: "跳过：未超过阈值",
        tw: "跳過：未超過閾值",
        ja: "スキップ: しきい値未満",
        ko: "건너뜀: 기준 미만",
        de: "Übersprungen: unter dem Grenzwert",
        fr: "Ignoré : sous le seuil",
    }
    CLEANUP_PROCESS_WOULD_TERMINATE {
        en: "Would clean up",
        zh: "将清理",
        tw: "將清理",
        ja: "整理されます",
        ko: "정리 예정",
        de: "Würde beendet",
        fr: "Serait nettoyé",
    }
    CLEANUP_PROCESS_TERMINATED {
        en: "Sent SIGTERM",
        zh: "已发送 SIGTERM",
        tw: "已傳送 SIGTERM",
        ja: "SIGTERM を送信しました",
        ko: "SIGTERM을 보냈습니다",
        de: "SIGTERM gesendet",
        fr: "SIGTERM envoyé",
    }
    CLEANUP_PROCESS_FAILED {
        en: "Cleanup failed",
        zh: "清理失败",
        tw: "清理失敗",
        ja: "整理できませんでした",
        ko: "정리하지 못했습니다",
        de: "Beenden fehlgeschlagen",
        fr: "Échec du nettoyage",
    }
    CLEANUP_NONE {
        en: "No running deckclip mcp serve processes were found.",
        zh: "未发现运行中的 deckclip mcp serve 进程。",
        tw: "未發現執行中的 deckclip mcp serve 程序。",
        ja: "実行中の deckclip mcp serve プロセスはありません。",
        ko: "실행 중인 deckclip mcp serve 프로세스가 없습니다.",
        de: "Kein laufender deckclip-mcp-serve-Prozess gefunden.",
        fr: "Aucun processus deckclip mcp serve en cours.",
    }
    SETUP_LABEL_PATH {
        en: "Config path:",
        zh: "配置路径:",
        tw: "設定路徑:",
        ja: "設定パス:",
        ko: "설정 경로:",
        de: "Konfigurationspfad:",
        fr: "Chemin de configuration :",
    }
    SETUP_LABEL_COMMAND {
        en: "Launch command:",
        zh: "启动命令:",
        tw: "啟動命令:",
        ja: "起動コマンド:",
        ko: "실행 명령:",
        de: "Startbefehl:",
        fr: "Commande de lancement :",
    }
    SETUP_LABEL_BACKUP {
        en: "Backup:",
        zh: "备份文件:",
        tw: "備份檔:",
        ja: "バックアップ:",
        ko: "백업 파일:",
        de: "Sicherung:",
        fr: "Sauvegarde :",
    }
    SETUP_MODE_PREVIEW {
        en: "Preview",
        zh: "预览",
        tw: "預覽",
        ja: "プレビュー",
        ko: "미리보기",
        de: "Vorschau",
        fr: "Aperçu",
    }
    SETUP_MODE_WRITTEN {
        en: "Written",
        zh: "已写入",
        tw: "已寫入",
        ja: "書き込み済み",
        ko: "기록됨",
        de: "Geschrieben",
        fr: "Écrit",
    }
    SETUP_MODE_ALREADY_PRESENT {
        en: "Already present",
        zh: "已存在",
        tw: "已存在",
        ja: "既に存在",
        ko: "이미 존재함",
        de: "Bereits vorhanden",
        fr: "Déjà présent",
    }
    SETUP_NOTE_RESTART_CLIENT {
        en: "Restart the target client, or reload the current workspace, after writing the config.",
        zh: "写入后请重启对应客户端，或重新加载当前工作区。",
        tw: "寫入後請重新啟動對應客戶端，或重新載入目前工作區。",
        ja: "設定を書き込んだ後、対象クライアントを再起動するか、現在のワークスペースを再読み込みしてください。",
        ko: "설정을 기록한 뒤 대상 클라이언트를 다시 시작하거나 현재 워크스페이스를 다시 불러오세요.",
        de: "Starten Sie den Ziel-Client nach dem Schreiben neu oder laden Sie den aktuellen Arbeitsbereich neu.",
        fr: "Redémarrez le client cible, ou rechargez l'espace de travail actuel, après l'écriture de la configuration.",
    }
    SETUP_NOTE_CURSOR_GLOBAL {
        en: "Cursor writes to the global config at ~/.cursor/mcp.json by default; use --path if you want a project-scoped .cursor/mcp.json instead.",
        zh: "Cursor 默认会写到全局配置 ~/.cursor/mcp.json；如需项目级配置，可改用 --path 指向项目内 .cursor/mcp.json。",
        tw: "Cursor 預設會寫到全域設定 ~/.cursor/mcp.json；如需專案層級設定，可改用 --path 指向專案內 .cursor/mcp.json。",
        ja: "Cursor は既定で全体設定 ~/.cursor/mcp.json に書き込みます。プロジェクトだけに設定するには --path でプロジェクトの .cursor/mcp.json を指定します。",
        ko: "Cursor는 기본적으로 전역 설정 ~/.cursor/mcp.json에 씁니다. 프로젝트에만 설정하려면 --path로 프로젝트의 .cursor/mcp.json을 지정하세요.",
        de: "Cursor wird standardmäßig global in ~/.cursor/mcp.json eingerichtet; mit --path geht auch die .cursor/mcp.json eines Projekts.",
        fr: "Par défaut, Cursor est configuré globalement dans ~/.cursor/mcp.json ; --path permet de viser le .cursor/mcp.json d’un projet.",
    }
    SETUP_WIZARD_TITLE {
        en: "Deck MCP setup wizard",
        zh: "Deck MCP 配置向导",
        tw: "Deck MCP 設定精靈",
        ja: "Deck MCP の設定",
        ko: "Deck MCP 설정 마법사",
        de: "Deck-MCP-Einrichtung",
        fr: "Configuration MCP de Deck",
    }
    SETUP_WIZARD_HINT {
        en: "Up/Down to move, Space to toggle, Enter to save, Esc/Q to cancel",
        zh: "↑/↓ 移动  Space 选择/取消  Enter 保存  Esc/Q 取消",
        tw: "↑/↓ 移動  Space 選擇/取消  Enter 儲存  Esc/Q 取消",
        ja: "Up/Down to move, Space to toggle, Enter to save, Esc/Q to cancel",
        ko: "↑/↓ 이동  Space 선택/해제  Enter 저장  Esc/Q 취소",
        de: "Up/Down to move, Space to toggle, Enter to save, Esc/Q to cancel",
        fr: "Up/Down to move, Space to toggle, Enter to save, Esc/Q to cancel",
    }
    SETUP_WIZARD_NONE_DETECTED {
        en: "No supported MCP clients were detected.",
        zh: "未检测到已安装的受支持 MCP 客户端。",
        tw: "未偵測到已安裝的支援 MCP 客戶端。",
        ja: "対応する MCP クライアントが見つかりません。",
        ko: "지원되는 MCP 클라이언트를 감지하지 못했습니다.",
        de: "Kein unterstützter MCP-Client gefunden.",
        fr: "Aucun client MCP pris en charge n’a été trouvé.",
    }
    SETUP_WIZARD_NONE_DETECTED_HINT {
        en: "If you want to generate a snippet manually, use deckclip mcp setup --client <client>.",
        zh: "如需手动生成配置片段，可使用 deckclip mcp setup --client <client>。",
        tw: "如需手動生成設定片段，可使用 deckclip mcp setup --client <client>。",
        ja: "手動で設定するには deckclip mcp setup --client <client> を使います。",
        ko: "수동으로 설정 스니펫을 만들려면 deckclip mcp setup --client <client> 를 사용하세요.",
        de: "Einen Konfigurationsausschnitt gibt deckclip mcp setup --client <client> aus.",
        fr: "Pour obtenir un extrait de configuration : deckclip mcp setup --client <client>.",
    }
    SETUP_WIZARD_NO_SELECTION {
        en: "No clients selected. No changes were written.",
        zh: "未选择任何客户端，未写入配置。",
        tw: "未選擇任何客戶端，未寫入設定。",
        ja: "何も選ばれていないため、変更していません。",
        ko: "선택된 클라이언트가 없습니다. 설정을 기록하지 않았습니다.",
        de: "Nichts ausgewählt, nichts geändert.",
        fr: "Rien de sélectionné, rien de modifié.",
    }
    ERROR_HOME_UNAVAILABLE {
        en: "Unable to determine the current user's HOME directory",
        zh: "无法确定当前用户的 HOME 目录",
        tw: "無法確定目前使用者的 HOME 目錄",
        ja: "現在のユーザーの HOME ディレクトリを特定できません",
        ko: "현재 사용자의 HOME 디렉터리를 확인할 수 없습니다",
        de: "Das HOME-Verzeichnis des aktuellen Benutzers konnte nicht ermittelt werden",
        fr: "Impossible de déterminer le répertoire HOME de l'utilisateur courant",
    }
    ERROR_INITIALIZE_TIMEOUT {
        en: "Deck MCP bridge did not receive an initialize request within {0} seconds after launch, so it exited to avoid a stale process",
        zh: "Deck MCP bridge 启动后 {0} 秒内未收到 initialize 请求，已退出以避免残留进程",
        tw: "Deck MCP bridge 啟動後 {0} 秒內未收到 initialize 請求，已退出以避免殘留程序",
        ja: "起動から {0} 秒以内に initialize リクエストが届かなかったため、Deck MCP bridge を終了しました",
        ko: "시작 후 {0}초 안에 initialize 요청이 오지 않아 Deck MCP bridge를 종료했습니다",
        de: "Die Deck-MCP-Bridge hat {0} Sekunden nach dem Start keine initialize-Anfrage erhalten und sich beendet",
        fr: "Le pont MCP de Deck n’a reçu aucune requête initialize en {0} secondes et s’est arrêté",
    }
    ERROR_CLEANUP_INVALID_IDLE_HOURS {
        en: "--idle-hours must be a number greater than or equal to 0",
        zh: "--idle-hours 必须是大于等于 0 的数字",
        tw: "--idle-hours 必須是大於等於 0 的數字",
        ja: "--idle-hours には 0 以上の数を指定してください",
        ko: "--idle-hours는 0 이상의 숫자여야 합니다",
        de: "--idle-hours muss eine Zahl ab 0 sein",
        fr: "--idle-hours doit être un nombre supérieur ou égal à 0",
    }
    ERROR_LATEST_CLIPBOARD_MISSING_TEXT {
        en: "The latest clipboard item does not contain a text field that this MCP tool can use",
        zh: "最新剪贴板项里没有可供 MCP tool 使用的文本字段",
        tw: "最新剪貼板項目裡沒有可供此 MCP tool 使用的文字欄位",
        ja: "最新のクリップボード項目に、この MCP ツールが利用できる text フィールドがありません",
        ko: "최신 클립보드 항목에 이 MCP 도구가 사용할 text 필드가 없습니다",
        de: "Der neueste Zwischenablageeintrag enthält kein Textfeld, das dieses MCP-Tool verwenden kann",
        fr: "Le dernier élément du presse-papiers ne contient pas de champ texte exploitable par cet outil MCP",
    }
    ERROR_SETUP_PATH_REQUIRES_SINGLE_CLIENT {
        en: "Custom --path requires a single --client target",
        zh: "自定义 --path 需要先指定单个 --client",
        tw: "自訂 --path 需要先指定單一 --client",
        ja: "カスタム --path を使うには単一の --client 指定が必要です",
        ko: "사용자 지정 --path 는 단일 --client 대상이 필요합니다",
        de: "Ein benutzerdefinierter --path erfordert genau ein --client-Ziel",
        fr: "Un --path personnalisé nécessite une cible --client unique",
    }
    ERROR_SETUP_INVALID_JSON {
        en: "The config file is not valid JSON: {0} ({1})",
        zh: "配置文件不是有效 JSON: {0} ({1})",
        tw: "設定檔不是有效 JSON: {0} ({1})",
        ja: "設定ファイルが有効な JSON ではありません: {0} ({1})",
        ko: "설정 파일이 올바른 JSON이 아닙니다: {0} ({1})",
        de: "Die Konfigurationsdatei ist kein gültiges JSON: {0} ({1})",
        fr: "Le fichier de configuration n'est pas un JSON valide : {0} ({1})",
    }
    ERROR_SETUP_INVALID_ROOT {
        en: "The config file root must be an object: {0}",
        zh: "配置文件根节点必须是对象: {0}",
        tw: "設定檔根節點必須是物件: {0}",
        ja: "設定ファイルのルートはオブジェクトである必要があります: {0}",
        ko: "설정 파일의 루트는 객체여야 합니다: {0}",
        de: "Die Wurzel der Konfigurationsdatei muss ein Objekt sein: {0}",
        fr: "La racine du fichier de configuration doit être un objet : {0}",
    }
    ERROR_SETUP_INVALID_SECTION {
        en: "The {0} section in the config file must be an object: {1}",
        zh: "配置文件中的 {0} 节点必须是对象: {1}",
        tw: "設定檔中的 {0} 節點必須是物件: {1}",
        ja: "設定ファイル内の {0} セクションはオブジェクトである必要があります: {1}",
        ko: "설정 파일의 {0} 섹션은 객체여야 합니다: {1}",
        de: "Der Abschnitt {0} in der Konfigurationsdatei muss ein Objekt sein: {1}",
        fr: "La section {0} du fichier de configuration doit être un objet : {1}",
    }
}
