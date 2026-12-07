//! Texts for AI accounts, models and usage.

use super::texts;

texts! {
    TITLE {
        en: "AI accounts", zh: "AI 账户", tw: "AI 帳號", ja: "AI アカウント", ko: "AI 계정", de: "KI-Konten", fr: "Comptes IA",
    }
    CONNECTED_ONES {
        en: "Connected", zh: "已连接", tw: "已連接", ja: "接続済み", ko: "연결됨", de: "Verbunden", fr: "Connectés",
    }
    OTHERS {
        en: "Add an account", zh: "添加账户", tw: "加入帳號", ja: "アカウントを追加", ko: "계정 추가", de: "Konto hinzufügen", fr: "Ajouter un compte",
    }
    PLAN {
        en: "Subscription", zh: "订阅", tw: "訂閱", ja: "サブスクリプション", ko: "구독", de: "Abo", fr: "Abonnement",
    }
    API_KEY {
        en: "API key", zh: "API Key", tw: "API Key", ja: "API キー", ko: "API 키", de: "API-Schlüssel", fr: "Clé API",
    }
    ON_THIS_MAC {
        en: "On this Mac", zh: "在这台 Mac 上运行", tw: "在這台 Mac 上執行", ja: "この Mac で実行", ko: "이 Mac에서 실행", de: "Auf diesem Mac", fr: "Sur ce Mac",
    }
    SIGNED_OUT {
        en: "Signed out", zh: "登录已失效", tw: "登入已失效", ja: "サインアウト済み", ko: "로그아웃됨", de: "Abgemeldet", fr: "Déconnecté",
    }
    TOOL_MISSING {
        en: "Its command-line tool is not installed", zh: "未安装对应的命令行工具", tw: "未安裝對應的命令列工具", ja: "コマンドラインツールが未インストール", ko: "명령줄 도구가 설치되지 않음", de: "Das Befehlszeilenprogramm fehlt", fr: "Son outil en ligne de commande n’est pas installé",
    }
    UNREACHABLE {
        en: "Cannot be reached", zh: "无法连接", tw: "無法連線", ja: "接続できません", ko: "연결할 수 없음", de: "Nicht erreichbar", fr: "Injoignable",
    }
    NO_SUCH_ACCOUNT {
        en: "There is no account called {0}. Use one of: {1}",
        zh: "没有名为 {0} 的账户。可用：{1}",
        tw: "沒有名為 {0} 的帳號。可用：{1}",
        ja: "{0} というアカウントはありません。使えるもの: {1}",
        ko: "{0}(이)라는 계정이 없습니다. 사용할 수 있는 이름: {1}",
        de: "Es gibt kein Konto namens {0}. Möglich sind: {1}",
        fr: "Aucun compte ne s’appelle {0}. Possibles : {1}",
    }

    // ─── Connecting ───
    CONNECT {
        en: "Connect {0}", zh: "连接 {0}", tw: "連接 {0}", ja: "{0} を接続", ko: "{0} 연결", de: "{0} verbinden", fr: "Connecter {0}",
    }
    CONNECTED {
        en: "{0} is connected", zh: "已连接 {0}", tw: "已連接 {0}", ja: "{0} を接続しました", ko: "{0}에 연결됨", de: "{0} ist verbunden", fr: "{0} est connecté",
    }
    REMOVED {
        en: "{0} removed from Deck", zh: "已从 Deck 移除 {0}", tw: "已從 Deck 移除 {0}", ja: "{0} を Deck から削除しました", ko: "Deck에서 {0} 제거됨", de: "{0} aus Deck entfernt", fr: "{0} retiré de Deck",
    }
    CHECKING {
        en: "Checking {0}", zh: "正在检查 {0}", tw: "正在檢查 {0}", ja: "{0} を確認中", ko: "{0} 확인 중", de: "{0} wird geprüft", fr: "Vérification de {0}",
    }
    TRYING {
        en: "Trying it out", zh: "正在验证", tw: "正在驗證", ja: "確認中", ko: "확인 중", de: "Wird ausprobiert", fr: "Essai en cours",
    }
    IN_THE_BROWSER {
        en: "Sign in in your browser. This goes on by itself afterwards.",
        zh: "请在浏览器里登录，完成后这里会自动继续。",
        tw: "請在瀏覽器裡登入，完成後這裡會自動繼續。",
        ja: "ブラウザでサインインしてください。終わると自動で続きます。",
        ko: "브라우저에서 로그인하세요. 끝나면 자동으로 이어집니다.",
        de: "Melden Sie sich im Browser an. Danach geht es hier von selbst weiter.",
        fr: "Connectez-vous dans votre navigateur. La suite est automatique.",
    }
    OPEN_THIS {
        en: "Open this address in your browser and sign in there:",
        zh: "请在浏览器里打开这个地址并登录：",
        tw: "請在瀏覽器裡打開這個網址並登入：",
        ja: "このアドレスをブラウザで開いてサインインしてください:",
        ko: "브라우저에서 이 주소를 열고 로그인하세요:",
        de: "Öffnen Sie diese Adresse im Browser und melden Sie sich dort an:",
        fr: "Ouvrez cette adresse dans votre navigateur et connectez-vous :",
    }
    TOOL_SIGNS_IN {
        en: "{0} signs in with a command of its own:",
        zh: "{0} 用自己的命令登录：",
        tw: "{0} 用自己的指令登入：",
        ja: "{0} は専用のコマンドでサインインします:",
        ko: "{0}은(는) 자체 명령으로 로그인합니다:",
        de: "{0} meldet sich mit einem eigenen Befehl an:",
        fr: "{0} se connecte avec sa propre commande :",
    }
    STILL_SIGNED_OUT {
        en: "{0} is still signed out. Try again:",
        zh: "{0} 还没有登录。再试一次：",
        tw: "{0} 還沒有登入。再試一次：",
        ja: "{0} はまだサインインしていません。もう一度:",
        ko: "{0}이(가) 아직 로그인되지 않았습니다. 다시 시도:",
        de: "{0} ist noch nicht angemeldet. Noch einmal:",
        fr: "{0} n’est toujours pas connecté. Réessayez :",
    }
    INSTALL_TOOL {
        en: "{0} works through {1}, which is not installed yet. This installs it:",
        zh: "{0} 通过 {1} 工作，需要先安装：",
        tw: "{0} 透過 {1} 運作，需要先安裝：",
        ja: "{0} には {1} が必要です。次のコマンドでインストールします:",
        ko: "{0}에는 {1}이(가) 필요합니다. 다음 명령으로 설치합니다:",
        de: "{0} läuft über {1}, das noch fehlt. Das installiert es:",
        fr: "{0} fonctionne avec {1}, qui n’est pas encore installé. Pour l’installer :",
    }
    RUN_KEYS {
        en: "↵ run it here · esc cancel", zh: "↵ 在这里运行 · esc 取消", tw: "↵ 在這裡執行 · esc 取消", ja: "↵ ここで実行 · esc キャンセル", ko: "↵ 여기서 실행 · esc 취소", de: "↵ hier ausführen · esc abbrechen", fr: "↵ lancer ici · esc annuler",
    }
    PASTE_KEY {
        en: "Paste the key", zh: "粘贴 Key", tw: "貼上 Key", ja: "キーをペースト", ko: "키 붙여넣기", de: "Schlüssel einsetzen", fr: "Collez la clé",
    }
    ADDRESS {
        en: "Address", zh: "地址", tw: "位址", ja: "アドレス", ko: "주소", de: "Adresse", fr: "Adresse",
    }
    KEY_OPTIONAL {
        en: "Only if the server asks for one", zh: "服务器需要时填写", tw: "伺服器需要時填寫", ja: "サーバーが求める場合のみ", ko: "서버가 요구할 때만", de: "Nur falls der Server einen verlangt", fr: "Seulement si le serveur en demande une",
    }
    KEY_NEEDED {
        en: "The key is missing.", zh: "还没有填写 Key。", tw: "還沒有填寫 Key。", ja: "キーが入力されていません。", ko: "키가 없습니다.", de: "Der Schlüssel fehlt.", fr: "Il manque la clé.",
    }
    SAVED_BUT {
        en: "Saved, but it did not work: {0}", zh: "已保存，但验证没有通过：{0}", tw: "已儲存，但驗證沒有通過：{0}", ja: "保存しましたが、使えませんでした: {0}", ko: "저장했지만 작동하지 않았습니다: {0}", de: "Gesichert, aber es hat nicht funktioniert: {0}", fr: "Enregistré, mais cela n’a pas fonctionné : {0}",
    }
    SIGN_IN_AGAIN {
        en: "Sign in again", zh: "重新登录", tw: "重新登入", ja: "もう一度サインイン", ko: "다시 로그인", de: "Erneut anmelden", fr: "Se reconnecter",
    }
    CHANGE_KEY {
        en: "Change the key or address", zh: "更改 Key 或地址", tw: "更改 Key 或位址", ja: "キーまたはアドレスを変更", ko: "키 또는 주소 변경", de: "Schlüssel oder Adresse ändern", fr: "Modifier la clé ou l’adresse",
    }
    REMOVE {
        en: "Remove from Deck", zh: "从 Deck 移除", tw: "從 Deck 移除", ja: "Deck から削除", ko: "Deck에서 제거", de: "Aus Deck entfernen", fr: "Retirer de Deck",
    }
    LIST_KEYS {
        en: "↑↓ move · ↵ choose · esc done", zh: "↑↓ 移动 · ↵ 选择 · esc 完成", tw: "↑↓ 移動 · ↵ 選擇 · esc 完成", ja: "↑↓ 移動 · ↵ 選択 · esc 終わる", ko: "↑↓ 이동 · ↵ 선택 · esc 완료", de: "↑↓ bewegen · ↵ wählen · esc fertig", fr: "↑↓ déplacer · ↵ choisir · esc terminer",
    }
    FORM_KEYS {
        en: "↵ next · esc back", zh: "↵ 下一步 · esc 返回", tw: "↵ 下一步 · esc 返回", ja: "↵ 次へ · esc 戻る", ko: "↵ 다음 · esc 뒤로", de: "↵ weiter · esc zurück", fr: "↵ suivant · esc retour",
    }
    ESC_CANCELS {
        en: "esc cancel", zh: "esc 取消", tw: "esc 取消", ja: "esc キャンセル", ko: "esc 취소", de: "esc abbrechen", fr: "esc annuler",
    }

    // ─── The model ───
    MODEL {
        en: "Model", zh: "模型", tw: "模型", ja: "モデル", ko: "모델", de: "Modell", fr: "Modèle",
    }
    MODEL_KEYS {
        en: "↑↓ move · ←→ effort · ↵ choose · esc cancel",
        zh: "↑↓ 移动 · ←→ 推理强度 · ↵ 选择 · esc 取消",
        tw: "↑↓ 移動 · ←→ 推理強度 · ↵ 選擇 · esc 取消",
        ja: "↑↓ 移動 · ←→ 考える深さ · ↵ 選択 · esc キャンセル",
        ko: "↑↓ 이동 · ←→ 생각의 깊이 · ↵ 선택 · esc 취소",
        de: "↑↓ bewegen · ←→ Denkaufwand · ↵ wählen · esc abbrechen",
        fr: "↑↓ déplacer · ←→ réflexion · ↵ choisir · esc annuler",
    }
    MODEL_IS {
        en: "Model: {0}", zh: "模型：{0}", tw: "模型：{0}", ja: "モデル: {0}", ko: "모델: {0}", de: "Modell: {0}", fr: "Modèle : {0}",
    }
    AUTOMATIC {
        en: "Automatic", zh: "自动", tw: "自動", ja: "自動", ko: "자동", de: "Automatisch", fr: "Automatique",
    }
    NO_MODELS {
        en: "No AI account is connected. deckclip login adds one.",
        zh: "还没有连接 AI 账户。运行 deckclip login 添加。",
        tw: "還沒有連接 AI 帳號。執行 deckclip login 加入。",
        ja: "AI アカウントが接続されていません。deckclip login で追加します。",
        ko: "연결된 AI 계정이 없습니다. deckclip login으로 추가하세요.",
        de: "Kein KI-Konto verbunden. deckclip login fügt eines hinzu.",
        fr: "Aucun compte IA n’est connecté. deckclip login en ajoute un.",
    }

    // ─── Usage ───
    RESETS {
        en: "resets {0}", zh: "{0} 重置", tw: "{0} 重置", ja: "{0} にリセット", ko: "{0}에 초기화", de: "neu ab {0}", fr: "réinitialisé {0}",
    }
    NO_USAGE {
        en: "No connected plan says how much of it is used.",
        zh: "已连接的账户没有提供用量。",
        tw: "已連接的帳號沒有提供用量。",
        ja: "使用量を確認できるプランはありません。",
        ko: "사용량을 알려 주는 플랜이 없습니다.",
        de: "Kein verbundenes Abo nennt seinen Verbrauch.",
        fr: "Aucun abonnement connecté n’indique son utilisation.",
    }
}
