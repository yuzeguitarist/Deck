//! Texts of the MCP command, its setup and the tools it offers.

use super::texts;

texts! {
    HEALTH_OK {
        en: "ok — connected to Deck", zh: "ok — 已连接 Deck", tw: "ok — 已連接 Deck", ja: "ok — Deck に接続済み", ko: "ok — Deck에 연결됨", de: "ok — mit Deck verbunden", fr: "ok — connecté à Deck",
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
        en: "Found", zh: "已找到", tw: "已找到", ja: "あり", ko: "있음", de: "Vorhanden", fr: "Présent",
    }
    STATUS_MISSING {
        en: "Not found", zh: "未找到", tw: "未找到", ja: "なし", ko: "없음", de: "Nicht gefunden", fr: "Introuvable",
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
        en: "To connect an AI app, run deckclip mcp.",
        zh: "若要连接 AI App，请运行 deckclip mcp。",
        tw: "若要連接 AI App，請執行 deckclip mcp。",
        ja: "AI アプリを接続するには deckclip mcp を実行します。",
        ko: "AI 앱을 연결하려면 deckclip mcp를 실행하세요.",
        de: "Um eine KI-App zu verbinden, führen Sie deckclip mcp aus.",
        fr: "Pour connecter une app d’IA, exécutez deckclip mcp.",
    }
    DOCTOR_SECTION_BRIDGE {
        en: "Command", zh: "命令", tw: "指令", ja: "コマンド", ko: "명령어", de: "Befehl", fr: "Commande",
    }
    DOCTOR_SECTION_SERVICE {
        en: "Deck connection", zh: "Deck 连接", tw: "Deck 連線", ja: "Deck との接続", ko: "Deck 연결", de: "Verbindung zu Deck", fr: "Connexion à Deck",
    }
    DOCTOR_SECTION_PROCESSES {
        en: "Running MCP servers", zh: "正在运行的 MCP 服务器", tw: "正在執行的 MCP 伺服器", ja: "実行中の MCP サーバ", ko: "실행 중인 MCP 서버", de: "Aktive MCP-Server", fr: "Serveurs MCP actifs",
    }
    DOCTOR_SECTION_TARGETS {
        en: "App configurations", zh: "App 配置", tw: "App 設定", ja: "アプリの構成", ko: "앱 구성", de: "App-Konfigurationen", fr: "Configuration des apps",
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
        en: "No MCP servers are running", zh: "没有正在运行的 MCP 服务器", tw: "沒有正在執行的 MCP 伺服器", ja: "実行中の MCP サーバはありません", ko: "실행 중인 MCP 서버 없음", de: "Keine aktiven MCP-Server", fr: "Aucun serveur MCP actif",
    }
    DOCTOR_TARGET_FILE_MISSING {
        en: "Not configured (no configuration file)",
        zh: "未配置（没有配置文件）",
        tw: "未設定（沒有設定檔）",
        ja: "未構成（構成ファイルなし）",
        ko: "구성되지 않음(구성 파일 없음)",
        de: "Nicht konfiguriert (keine Konfigurationsdatei)",
        fr: "Non configurée (aucun fichier de configuration)",
    }
    DOCTOR_TARGET_NOT_CONFIGURED {
        en: "Not configured", zh: "未配置", tw: "未設定", ja: "未構成", ko: "구성되지 않음", de: "Nicht konfiguriert", fr: "Non configurée",
    }
    DOCTOR_TARGET_CONFIGURED {
        en: "Configured", zh: "已配置", tw: "已設定", ja: "構成済み", ko: "구성됨", de: "Konfiguriert", fr: "Configurée",
    }
    DOCTOR_TARGET_INVALID_JSON {
        en: "The configuration file isn’t valid JSON: {0}",
        zh: "配置文件不是有效的 JSON：{0}",
        tw: "設定檔不是有效的 JSON：{0}",
        ja: "構成ファイルは有効な JSON ではありません: {0}",
        ko: "구성 파일이 유효한 JSON이 아닙니다: {0}",
        de: "Die Konfigurationsdatei ist kein gültiges JSON: {0}",
        fr: "Le fichier de configuration n’est pas un JSON valide : {0}",
    }
    DOCTOR_TARGET_READ_FAILED {
        en: "Can’t read the configuration file: {0}",
        zh: "无法读取配置文件：{0}",
        tw: "無法讀取設定檔：{0}",
        ja: "構成ファイルを読み取れません: {0}",
        ko: "구성 파일을 읽을 수 없습니다: {0}",
        de: "Die Konfigurationsdatei kann nicht gelesen werden: {0}",
        fr: "Impossible de lire le fichier de configuration : {0}",
    }
    CLEANUP_PROCESS_SKIPPED_CURRENT {
        en: "Skipped (this process)", zh: "已跳过（当前进程）", tw: "已略過（目前程序）", ja: "スキップ（このプロセス）", ko: "건너뜀(현재 프로세스)", de: "Übersprungen (dieser Prozess)", fr: "Ignoré (ce processus)",
    }
    CLEANUP_PROCESS_SKIPPED_TOO_YOUNG {
        en: "Skipped (started recently)", zh: "已跳过（最近启动）", tw: "已略過（最近啟動）", ja: "スキップ（最近開始）", ko: "건너뜀(최근에 시작됨)", de: "Übersprungen (kürzlich gestartet)", fr: "Ignoré (lancé récemment)",
    }
    CLEANUP_PROCESS_WOULD_TERMINATE {
        en: "Will be stopped", zh: "将停止", tw: "將停止", ja: "停止対象", ko: "중단 예정", de: "Wird gestoppt", fr: "Sera arrêté",
    }
    CLEANUP_PROCESS_TERMINATED {
        en: "Stopped", zh: "已停止", tw: "已停止", ja: "停止しました", ko: "중단됨", de: "Gestoppt", fr: "Arrêté",
    }
    CLEANUP_PROCESS_FAILED {
        en: "Can’t be stopped", zh: "无法停止", tw: "無法停止", ja: "停止できません", ko: "중단할 수 없음", de: "Kann nicht gestoppt werden", fr: "Impossible à arrêter",
    }
    CLEANUP_NONE {
        en: "No MCP servers are running.", zh: "没有正在运行的 MCP 服务器。", tw: "沒有正在執行的 MCP 伺服器。", ja: "実行中の MCP サーバはありません。", ko: "실행 중인 MCP 서버가 없습니다.", de: "Es sind keine MCP-Server aktiv.", fr: "Aucun serveur MCP n’est actif.",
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
        en: "Already configured", zh: "已配置", tw: "已設定", ja: "構成済み", ko: "이미 구성됨", de: "Bereits konfiguriert", fr: "Déjà configurée",
    }
    SETUP_NOTE_RESTART_CLIENT {
        en: "Restart the app for the changes to take effect.",
        zh: "请重新启动此 App 以使更改生效。",
        tw: "請重新啟動此 App 以使更改生效。",
        ja: "変更を有効にするには、アプリを再起動してください。",
        ko: "변경 사항을 적용하려면 앱을 재시작하세요.",
        de: "Starten Sie die App neu, damit die Änderungen wirksam werden.",
        fr: "Redémarrez l’app pour que les modifications prennent effet.",
    }
    SETUP_NOTE_CURSOR_GLOBAL {
        en: "The configuration is saved in ~/.cursor/mcp.json. To limit it to one project, set --path to .cursor/mcp.json in that project.",
        zh: "配置储存在 ~/.cursor/mcp.json 中。若要仅用于一个项目，请将 --path 设为该项目中的 .cursor/mcp.json。",
        tw: "設定儲存在 ~/.cursor/mcp.json 中。若要僅用於一個專案，請將 --path 設為該專案中的 .cursor/mcp.json。",
        ja: "構成は ~/.cursor/mcp.json に保存されます。1 つのプロジェクトに限定するには、--path にそのプロジェクトの .cursor/mcp.json を指定します。",
        ko: "구성은 ~/.cursor/mcp.json에 저장됩니다. 한 프로젝트에서만 사용하려면 --path를 해당 프로젝트의 .cursor/mcp.json으로 설정하세요.",
        de: "Die Konfiguration wird in ~/.cursor/mcp.json gesichert. Um sie auf ein Projekt zu beschränken, setzen Sie --path auf .cursor/mcp.json in diesem Projekt.",
        fr: "La configuration est enregistrée dans ~/.cursor/mcp.json. Pour la limiter à un projet, définissez --path sur le fichier .cursor/mcp.json de ce projet.",
    }
    SETUP_WIZARD_TITLE {
        en: "Choose the apps to connect to Deck",
        zh: "选择要连接到 Deck 的 App",
        tw: "選擇要連接到 Deck 的 App",
        ja: "Deck に接続するアプリを選択",
        ko: "Deck에 연결할 앱 선택",
        de: "Apps zum Verbinden mit Deck auswählen",
        fr: "Choisir les apps à connecter à Deck",
    }
    SETUP_WIZARD_HINT {
        en: "↑↓ move · space select · enter save · esc cancel",
        zh: "↑↓ 移动 · space 选择 · enter 保存 · esc 取消",
        tw: "↑↓ 移動 · space 選擇 · enter 儲存 · esc 取消",
        ja: "↑↓ 移動 · space 選択 · enter 保存 · esc キャンセル",
        ko: "↑↓ 이동 · space 선택 · enter 저장 · esc 취소",
        de: "↑↓ bewegen · space auswählen · enter sichern · esc abbrechen",
        fr: "↑↓ déplacer · space sélectionner · enter enregistrer · esc annuler",
    }
    SETUP_WIZARD_NONE_DETECTED {
        en: "No supported AI apps found.", zh: "找不到支持的 AI App。", tw: "找不到支援的 AI App。", ja: "対応している AI アプリが見つかりません。", ko: "지원되는 AI 앱을 찾을 수 없습니다.", de: "Keine unterstützten KI-Apps gefunden.", fr: "Aucune app d’IA compatible trouvée.",
    }
    SETUP_WIZARD_NONE_DETECTED_HINT {
        en: "To set up an app manually, run deckclip mcp setup --client <client>.",
        zh: "若要手动设置 App，请运行 deckclip mcp setup --client <client>。",
        tw: "若要手動設定 App，請執行 deckclip mcp setup --client <client>。",
        ja: "アプリを手動で設定するには deckclip mcp setup --client <client> を実行します。",
        ko: "앱을 수동으로 설정하려면 deckclip mcp setup --client <client>를 실행하세요.",
        de: "Um eine App manuell einzurichten, führen Sie deckclip mcp setup --client <client> aus.",
        fr: "Pour configurer une app manuellement, exécutez deckclip mcp setup --client <client>.",
    }
    SETUP_WIZARD_NO_SELECTION {
        en: "No apps were selected, so nothing was changed.",
        zh: "未选择 App，因此未进行更改。",
        tw: "未選擇 App，因此未進行更改。",
        ja: "アプリが選択されていないため、何も変更されていません。",
        ko: "선택한 앱이 없어 변경되지 않았습니다.",
        de: "Keine Apps ausgewählt, daher wurde nichts geändert.",
        fr: "Aucune app sélectionnée ; rien n’a été modifié.",
    }
    ERROR_HOME_UNAVAILABLE {
        en: "Can’t find your home folder", zh: "找不到个人文件夹", tw: "找不到個人專屬檔案夾", ja: "ホームフォルダが見つかりません", ko: "홈 폴더를 찾을 수 없습니다", de: "Der Benutzerordner wurde nicht gefunden", fr: "Dossier de départ introuvable",
    }
    ERROR_INITIALIZE_TIMEOUT {
        en: "The MCP server quit because no app connected within {0} seconds",
        zh: "{0} 秒内没有 App 连接，MCP 服务器已退出",
        tw: "{0} 秒內沒有 App 連接，MCP 伺服器已結束",
        ja: "{0} 秒以内にアプリが接続しなかったため、MCP サーバを終了しました",
        ko: "{0}초 안에 연결한 앱이 없어 MCP 서버가 종료되었습니다",
        de: "Der MCP-Server wurde beendet, da sich innerhalb von {0} Sekunden keine App verbunden hat",
        fr: "Le serveur MCP a quitté, car aucune app ne s’est connectée en {0} secondes",
    }
    ERROR_CLEANUP_INVALID_IDLE_HOURS {
        en: "--idle-hours must be 0 or greater",
        zh: "--idle-hours 必须大于或等于 0",
        tw: "--idle-hours 必須大於或等於 0",
        ja: "--idle-hours には 0 以上を指定してください",
        ko: "--idle-hours는 0 이상이어야 합니다",
        de: "--idle-hours muss 0 oder größer sein",
        fr: "--idle-hours doit être supérieur ou égal à 0",
    }
    ERROR_SETUP_PATH_REQUIRES_SINGLE_CLIENT {
        en: "To use --path, choose one app with --client",
        zh: "若要使用 --path，请用 --client 指定一个 App",
        tw: "若要使用 --path，請用 --client 指定一個 App",
        ja: "--path を使うには、--client でアプリを 1 つ指定してください",
        ko: "--path를 사용하려면 --client로 앱 하나를 지정하세요",
        de: "Um --path zu verwenden, wählen Sie mit --client eine App",
        fr: "Pour utiliser --path, choisissez une app avec --client",
    }
    ERROR_SETUP_INVALID_JSON {
        en: "{0} isn’t valid JSON: {1}", zh: "{0} 不是有效的 JSON：{1}", tw: "{0} 不是有效的 JSON：{1}", ja: "{0} は有効な JSON ではありません: {1}", ko: "{0}은(는) 유효한 JSON이 아닙니다: {1}", de: "{0} ist kein gültiges JSON: {1}", fr: "{0} n’est pas un JSON valide : {1}",
    }
    ERROR_SETUP_INVALID_ROOT {
        en: "{0} must contain a JSON object", zh: "{0} 必须包含一个 JSON 对象", tw: "{0} 必須包含一個 JSON 物件", ja: "{0} には JSON オブジェクトが必要です", ko: "{0}에는 JSON 객체가 있어야 합니다", de: "{0} muss ein JSON-Objekt enthalten", fr: "{0} doit contenir un objet JSON",
    }
    ERROR_SETUP_INVALID_SECTION {
        en: "“{0}” in {1} must be a JSON object",
        zh: "{1} 中的“{0}”必须是 JSON 对象",
        tw: "{1} 中的「{0}」必須是 JSON 物件",
        ja: "{1} の「{0}」は JSON オブジェクトである必要があります",
        ko: "{1}의 ‘{0}’은(는) JSON 객체여야 합니다",
        de: "„{0}“ in {1} muss ein JSON-Objekt sein",
        fr: "« {0} » dans {1} doit être un objet JSON",
    }
}
