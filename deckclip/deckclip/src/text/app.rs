//! Errors and texts that several commands use.

use super::texts;

texts! {
    NOT_RUNNING {
        en: "Can’t connect to Deck. Open Deck, then turn on Deck CLI in Settings > Deck CLI.",
        zh: "无法连接 Deck。请打开 Deck，然后在“设置”>“Deck CLI”中启用 Deck CLI。",
        tw: "無法連接 Deck。請打開 Deck，然後在「設定」>「Deck CLI」中啟用 Deck CLI。",
        ja: "Deck に接続できません。Deck を開き、「設定」>「Deck CLI」で Deck CLI をオンにしてください。",
        ko: "Deck에 연결할 수 없습니다. Deck을 열고 설정 > Deck CLI에서 Deck CLI를 켜세요.",
        de: "Keine Verbindung zu Deck. Öffnen Sie Deck und aktivieren Sie Deck CLI unter „Einstellungen“ > „Deck CLI“.",
        fr: "Impossible de se connecter à Deck. Ouvrez Deck, puis activez Deck CLI dans Réglages > Deck CLI.",
    }
    NO_TOKEN {
        en: "Can’t read {0}: {1}. Quit Deck, then open it again.",
        zh: "无法读取 {0}：{1}。请退出 Deck，然后重新打开。",
        tw: "無法讀取 {0}：{1}。請結束 Deck，然後重新打開。",
        ja: "{0} を読み取れません: {1}。Deck を終了して、もう一度開いてください。",
        ko: "{0}을(를) 읽을 수 없습니다: {1}. Deck을 종료한 후 다시 여세요.",
        de: "{0} kann nicht gelesen werden: {1}. Beenden Sie Deck und öffnen Sie es erneut.",
        fr: "Impossible de lire {0} : {1}. Quittez Deck, puis rouvrez-le.",
    }
    UNTRUSTED {
        en: "Can’t verify Deck, so nothing was sent. Use the deckclip installed with Deck.",
        zh: "无法验证 Deck，因此未发送任何内容。请使用随 Deck 安装的 deckclip。",
        tw: "無法驗證 Deck，因此未傳送任何內容。請使用隨 Deck 安裝的 deckclip。",
        ja: "Deck を確認できないため、何も送信していません。Deck に付属の deckclip を使用してください。",
        ko: "Deck을 확인할 수 없어 아무것도 보내지 않았습니다. Deck과 함께 설치된 deckclip을 사용하세요.",
        de: "Deck kann nicht überprüft werden. Es wurde nichts gesendet. Verwenden Sie das mit Deck installierte deckclip.",
        fr: "Impossible de vérifier Deck ; rien n’a été envoyé. Utilisez le deckclip installé avec Deck.",
    }
    CLOSED {
        en: "The connection to Deck was lost.",
        zh: "与 Deck 的连接已断开。",
        tw: "與 Deck 的連線已中斷。",
        ja: "Deck との接続が切れました。",
        ko: "Deck과의 연결이 끊어졌습니다.",
        de: "Die Verbindung zu Deck wurde unterbrochen.",
        fr: "La connexion à Deck a été interrompue.",
    }
    TIMEOUT {
        en: "Deck isn’t responding. Try again.",
        zh: "Deck 没有响应。请重试。",
        tw: "Deck 沒有回應。請重試。",
        ja: "Deck が応答していません。もう一度お試しください。",
        ko: "Deck이 응답하지 않습니다. 다시 시도하세요.",
        de: "Deck reagiert nicht. Versuchen Sie es erneut.",
        fr: "Deck ne répond pas. Réessayez.",
    }
    DIFFERENT_VERSION {
        en: "deckclip and Deck are different versions. Quit deckclip, then run it again.",
        zh: "deckclip 与 Deck 的版本不同。请退出 deckclip，然后重新运行。",
        tw: "deckclip 與 Deck 的版本不同。請結束 deckclip，然後重新執行。",
        ja: "deckclip と Deck のバージョンが異なります。deckclip を終了して、もう一度実行してください。",
        ko: "deckclip과 Deck의 버전이 다릅니다. deckclip을 종료한 후 다시 실행하세요.",
        de: "deckclip und Deck haben unterschiedliche Versionen. Beenden Sie deckclip und starten Sie es erneut.",
        fr: "deckclip et Deck n’ont pas la même version. Quittez deckclip, puis relancez-le.",
    }
    WAITING_FOR_INPUT {
        en: "Waiting for input. To continue without it, add < /dev/null.",
        zh: "正在等待输入。若要跳过，请添加 < /dev/null。",
        tw: "正在等待輸入。若要略過，請加上 < /dev/null。",
        ja: "入力を待っています。入力せずに続けるには < /dev/null を追加します。",
        ko: "입력을 기다리는 중입니다. 입력 없이 계속하려면 < /dev/null을 추가하세요.",
        de: "Wartet auf Eingabe. Um ohne Eingabe fortzufahren, fügen Sie < /dev/null hinzu.",
        fr: "En attente de données. Pour continuer sans, ajoutez < /dev/null.",
    }
    NEEDS_TEXT {
        en: "Enter text after the command, or pipe it in.",
        zh: "请在命令后输入文本，或通过管道传入。",
        tw: "請在指令後輸入文字，或透過管線傳入。",
        ja: "コマンドの後にテキストを入力するか、パイプで渡してください。",
        ko: "명령어 뒤에 텍스트를 입력하거나 파이프로 전달하세요.",
        de: "Geben Sie nach dem Befehl Text ein oder übergeben Sie ihn per Pipe.",
        fr: "Saisissez du texte après la commande ou transmettez-le par un tube.",
    }
    NEEDS_TERMINAL {
        en: "This command requires a terminal.",
        zh: "此命令需要在终端中运行。",
        tw: "此指令需要在終端機中執行。",
        ja: "このコマンドにはターミナルが必要です。",
        ko: "이 명령어에는 터미널이 필요합니다.",
        de: "Dieser Befehl erfordert ein Terminal.",
        fr: "Cette commande nécessite un terminal.",
    }
    UNKNOWN_COMMAND {
        en: "Can’t find the command “{0}”. To ask the AI, use deckclip -p \"{0}\".",
        zh: "找不到命令“{0}”。若要向 AI 提问，请使用 deckclip -p \"{0}\"。",
        tw: "找不到指令「{0}」。若要向 AI 提問，請使用 deckclip -p \"{0}\"。",
        ja: "コマンド「{0}」が見つかりません。AI に質問するには deckclip -p \"{0}\" を使います。",
        ko: "‘{0}’ 명령어를 찾을 수 없습니다. AI에게 질문하려면 deckclip -p \"{0}\"을(를) 사용하세요.",
        de: "Der Befehl „{0}“ wurde nicht gefunden. Um die KI zu fragen, verwenden Sie deckclip -p \"{0}\".",
        fr: "La commande « {0} » est introuvable. Pour interroger l’IA, utilisez deckclip -p \"{0}\".",
    }
    DID_YOU_MEAN {
        en: "Can’t find the command “{0}”. Did you mean {1}?",
        zh: "找不到命令“{0}”。你是否要使用 {1}？",
        tw: "找不到指令「{0}」。你是否要使用 {1}？",
        ja: "コマンド「{0}」が見つかりません。{1} ですか？",
        ko: "‘{0}’ 명령어를 찾을 수 없습니다. {1}을(를) 찾으셨나요?",
        de: "Der Befehl „{0}“ wurde nicht gefunden. Meinten Sie {1}?",
        fr: "La commande « {0} » est introuvable. Vouliez-vous dire {1} ?",
    }
    FILE_TOO_LARGE {
        en: "“{0}” is too large to attach.", zh: "“{0}”太大，无法附加。", tw: "「{0}」太大，無法附加。", ja: "「{0}」は大きすぎて添付できません。", ko: "‘{0}’은(는) 너무 커서 첨부할 수 없습니다.", de: "„{0}“ ist zu groß zum Anhängen.", fr: "« {0} » est trop volumineux pour être joint.",
    }
    CONNECTED {
        en: "Connected to Deck {0}",
        zh: "已连接 Deck {0}",
        tw: "已連接 Deck {0}",
        ja: "Deck {0} に接続しました",
        ko: "Deck {0}에 연결됨",
        de: "Mit Deck {0} verbunden",
        fr: "Connecté à Deck {0}",
    }
    JUST_NOW {
        en: "just now", zh: "刚刚", tw: "剛剛", ja: "たった今", ko: "방금", de: "gerade eben", fr: "à l’instant",
    }
    MINUTES_AGO {
        en: "{0} min ago", zh: "{0} 分钟前", tw: "{0} 分鐘前", ja: "{0} 分前", ko: "{0}분 전", de: "vor {0} Min.", fr: "il y a {0} min",
    }
    HOURS_AGO {
        en: "{0} h ago", zh: "{0} 小时前", tw: "{0} 小時前", ja: "{0} 時間前", ko: "{0}시간 전", de: "vor {0} Std.", fr: "il y a {0} h",
    }
    DAYS_AGO {
        en: "{0} d ago", zh: "{0} 天前", tw: "{0} 天前", ja: "{0} 日前", ko: "{0}일 전", de: "vor {0} T.", fr: "il y a {0} j",
    }
}
