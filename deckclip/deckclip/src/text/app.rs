//! Errors and texts that several commands use.

use super::texts;

texts! {
    NOT_RUNNING {
        en: "Deck is not running, or its command line is off. Open Deck and turn on Settings › Deck CLI.",
        zh: "连不上 Deck。请打开 Deck，并在「设置 › Deck CLI」里启用命令行。",
        tw: "連不上 Deck。請打開 Deck，並在「設定 › Deck CLI」裡啟用命令列。",
        ja: "Deck に接続できません。Deck を開き、「設定 › Deck CLI」でコマンドラインをオンにしてください。",
        ko: "Deck에 연결할 수 없습니다. Deck을 열고 설정 › Deck CLI에서 명령줄을 켜세요.",
        de: "Deck ist nicht erreichbar. Öffnen Sie Deck und aktivieren Sie die Befehlszeile unter Einstellungen › Deck CLI.",
        fr: "Deck est injoignable. Ouvrez Deck et activez la ligne de commande dans Réglages › Deck CLI.",
    }
    NO_TOKEN {
        en: "Cannot read {0}: {1}. Restart Deck to create it again.",
        zh: "无法读取 {0}：{1}。重新打开 Deck 会自动生成它。",
        tw: "無法讀取 {0}：{1}。重新打開 Deck 會自動產生它。",
        ja: "{0} を読み込めません: {1}。Deck を開き直すと作り直されます。",
        ko: "{0}을(를) 읽을 수 없습니다: {1}. Deck을 다시 열면 새로 만들어집니다.",
        de: "{0} kann nicht gelesen werden: {1}. Ein Neustart von Deck legt die Datei neu an.",
        fr: "Impossible de lire {0} : {1}. Relancez Deck pour le recréer.",
    }
    UNTRUSTED {
        en: "What answers at Deck's socket is not the Deck this deckclip belongs to. Nothing was sent.",
        zh: "响应请求的不是这个 deckclip 所属的 Deck，没有发送任何内容。",
        tw: "回應請求的不是這個 deckclip 所屬的 Deck，沒有傳送任何內容。",
        ja: "応答したのはこの deckclip が属する Deck ではありません。何も送信していません。",
        ko: "응답한 앱이 이 deckclip이 속한 Deck이 아닙니다. 아무것도 보내지 않았습니다.",
        de: "Am Socket von Deck antwortet nicht das Deck, zu dem dieses deckclip gehört. Es wurde nichts gesendet.",
        fr: "Ce qui répond n’est pas le Deck auquel ce deckclip appartient. Rien n’a été envoyé.",
    }
    CLOSED {
        en: "Deck closed the connection.",
        zh: "Deck 断开了连接。",
        tw: "Deck 中斷了連線。",
        ja: "Deck が接続を閉じました。",
        ko: "Deck이 연결을 끊었습니다.",
        de: "Deck hat die Verbindung beendet.",
        fr: "Deck a fermé la connexion.",
    }
    TIMEOUT {
        en: "Deck did not answer in time.",
        zh: "Deck 没有及时响应。",
        tw: "Deck 沒有及時回應。",
        ja: "Deck から時間内に応答がありませんでした。",
        ko: "Deck이 제때 응답하지 않았습니다.",
        de: "Deck hat nicht rechtzeitig geantwortet.",
        fr: "Deck n’a pas répondu à temps.",
    }
    DIFFERENT_VERSION {
        en: "This deckclip and Deck are not the same version. Start deckclip again after updating Deck.",
        zh: "deckclip 和 Deck 的版本不一致。更新 Deck 后请重新运行 deckclip。",
        tw: "deckclip 和 Deck 的版本不一致。更新 Deck 後請重新執行 deckclip。",
        ja: "deckclip と Deck のバージョンが違います。Deck を更新したら deckclip を起動し直してください。",
        ko: "deckclip과 Deck의 버전이 다릅니다. Deck을 업데이트한 뒤 deckclip을 다시 실행하세요.",
        de: "deckclip und Deck haben verschiedene Versionen. Starten Sie deckclip nach dem Update von Deck neu.",
        fr: "deckclip et Deck ne sont pas à la même version. Relancez deckclip après la mise à jour de Deck.",
    }
    WAITING_FOR_INPUT {
        en: "Waiting for input. Add < /dev/null to go on without it.",
        zh: "正在等待输入，不需要时在命令后加上 < /dev/null。",
        tw: "正在等待輸入，不需要時在指令後加上 < /dev/null。",
        ja: "入力を待っています。不要なら < /dev/null を付けてください。",
        ko: "입력을 기다리는 중입니다. 필요 없으면 < /dev/null을 붙이세요.",
        de: "Wartet auf Eingabe. Mit < /dev/null geht es ohne weiter.",
        fr: "En attente de données. Ajoutez < /dev/null pour s’en passer.",
    }
    NEEDS_TEXT {
        en: "Give the text as an argument, or pipe it in.",
        zh: "请把文本写在命令后面，或用管道传入。",
        tw: "請把文字寫在指令後面，或用管線傳入。",
        ja: "テキストを引数で渡すか、パイプで入力してください。",
        ko: "텍스트를 인수로 주거나 파이프로 넣으세요.",
        de: "Geben Sie den Text als Argument an oder leiten Sie ihn per Pipe weiter.",
        fr: "Donnez le texte en argument, ou par un tube.",
    }
    NEEDS_TERMINAL {
        en: "This needs a terminal to draw in.",
        zh: "这个命令需要在终端里运行。",
        tw: "這個指令需要在終端機裡執行。",
        ja: "このコマンドはターミナルで実行してください。",
        ko: "이 명령은 터미널에서 실행해야 합니다.",
        de: "Dieser Befehl braucht ein Terminal.",
        fr: "Cette commande a besoin d’un terminal.",
    }
    UNKNOWN_COMMAND {
        en: "“{0}” is not a command. To ask the AI, use deckclip -p \"{0}\".",
        zh: "没有“{0}”这个命令。想问 AI 的话，请用 deckclip -p \"{0}\"。",
        tw: "沒有“{0}”這個指令。想問 AI 的話，請用 deckclip -p \"{0}\"。",
        ja: "「{0}」というコマンドはありません。AI に聞くには deckclip -p \"{0}\" を使います。",
        ko: "“{0}” 명령은 없습니다. AI에게 물으려면 deckclip -p \"{0}\"을(를) 쓰세요.",
        de: "„{0}“ ist kein Befehl. Fragen an die KI: deckclip -p \"{0}\".",
        fr: "« {0} » n’est pas une commande. Pour interroger l’IA : deckclip -p \"{0}\".",
    }
    DID_YOU_MEAN {
        en: "“{0}” is not a command. Did you mean {1}?",
        zh: "没有“{0}”这个命令。是不是想用 {1}？",
        tw: "沒有“{0}”這個指令。是不是想用 {1}？",
        ja: "「{0}」というコマンドはありません。{1} のことですか？",
        ko: "“{0}” 명령은 없습니다. {1}을(를) 찾으셨나요?",
        de: "„{0}“ ist kein Befehl. Meinten Sie {1}?",
        fr: "« {0} » n’est pas une commande. Vouliez-vous dire {1} ?",
    }
    FILE_TOO_LARGE {
        en: "{0} is too large to attach.",
        zh: "{0} 太大，无法附上。",
        tw: "{0} 太大，無法附上。",
        ja: "{0} は大きすぎて添付できません。",
        ko: "{0}은(는) 너무 커서 첨부할 수 없습니다.",
        de: "{0} ist zu groß zum Anhängen.",
        fr: "{0} est trop volumineux pour être joint.",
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
