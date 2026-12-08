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
        en: "API key", zh: "API 密钥", tw: "API 金鑰", ja: "API キー", ko: "API 키", de: "API-Schlüssel", fr: "Clé API",
    }
    ON_THIS_MAC {
        en: "On this Mac", zh: "在此 Mac 上", tw: "在此 Mac 上", ja: "この Mac 上", ko: "이 Mac", de: "Auf diesem Mac", fr: "Sur ce Mac",
    }
    SIGNED_OUT {
        en: "Not signed in", zh: "未登录", tw: "未登入", ja: "未サインイン", ko: "로그인 안 됨", de: "Nicht angemeldet", fr: "Non connecté",
    }
    TOOL_MISSING {
        en: "Command-line tool not installed", zh: "未安装命令行工具", tw: "未安裝命令列工具", ja: "コマンドラインツール未インストール", ko: "명령어 라인 도구가 설치되지 않음", de: "Befehlszeilenprogramm nicht installiert", fr: "Outil de ligne de commande non installé",
    }
    UNREACHABLE {
        en: "Can’t connect", zh: "无法连接", tw: "無法連接", ja: "接続できません", ko: "연결할 수 없음", de: "Keine Verbindung", fr: "Connexion impossible",
    }
    NO_SUCH_ACCOUNT {
        en: "Can’t find an account named “{0}”. Available accounts: {1}",
        zh: "找不到账户“{0}”。可用账户：{1}",
        tw: "找不到帳號「{0}」。可用帳號：{1}",
        ja: "「{0}」というアカウントが見つかりません。使用できるアカウント: {1}",
        ko: "‘{0}’ 계정을 찾을 수 없습니다. 사용 가능한 계정: {1}",
        de: "Das Konto „{0}“ wurde nicht gefunden. Verfügbare Konten: {1}",
        fr: "Le compte « {0} » est introuvable. Comptes disponibles : {1}",
    }

    // ─── Connecting ───
    CONNECT {
        en: "Connect {0}", zh: "连接 {0}", tw: "連接 {0}", ja: "{0} を接続", ko: "{0} 연결", de: "{0} verbinden", fr: "Connecter {0}",
    }
    CONNECTED {
        en: "{0} connected", zh: "已连接 {0}", tw: "已連接 {0}", ja: "{0} に接続しました", ko: "{0} 연결됨", de: "{0} verbunden", fr: "{0} connecté",
    }
    REMOVED {
        en: "{0} removed", zh: "已移除 {0}", tw: "已移除 {0}", ja: "{0} を削除しました", ko: "{0} 제거됨", de: "{0} entfernt", fr: "{0} supprimé",
    }
    CHECKING {
        en: "Checking {0}", zh: "正在检查 {0}", tw: "正在檢查 {0}", ja: "{0} を確認中", ko: "{0} 확인 중", de: "{0} wird geprüft", fr: "Vérification de {0}",
    }
    TRYING {
        en: "Verifying", zh: "正在验证", tw: "正在驗證", ja: "確認中", ko: "확인 중", de: "Wird überprüft", fr: "Vérification",
    }
    IN_THE_BROWSER {
        en: "Finish signing in from your browser.",
        zh: "请在浏览器中完成登录。",
        tw: "請在瀏覽器中完成登入。",
        ja: "ブラウザでサインインを完了してください。",
        ko: "브라우저에서 로그인을 완료하세요.",
        de: "Schließen Sie die Anmeldung im Browser ab.",
        fr: "Terminez la connexion dans le navigateur.",
    }
    OPEN_THIS {
        en: "To sign in, open this address in your browser:",
        zh: "若要登录，请在浏览器中打开此地址：",
        tw: "若要登入，請在瀏覽器中打開此位址：",
        ja: "サインインするには、ブラウザでこのアドレスを開きます:",
        ko: "로그인하려면 브라우저에서 다음 주소를 여세요:",
        de: "Öffnen Sie zum Anmelden diese Adresse im Browser:",
        fr: "Pour vous connecter, ouvrez cette adresse dans le navigateur :",
    }
    TOOL_SIGNS_IN {
        en: "To sign in to {0}, run:", zh: "若要登录 {0}，请运行：", tw: "若要登入 {0}，請執行：", ja: "{0} にサインインするには、次を実行します:", ko: "{0}에 로그인하려면 다음을 실행하세요:", de: "Um sich bei {0} anzumelden, führen Sie Folgendes aus:", fr: "Pour vous connecter à {0}, exécutez :",
    }
    STILL_SIGNED_OUT {
        en: "You’re not signed in to {0}. To try again, run:",
        zh: "未登录 {0}。若要重试，请运行：",
        tw: "未登入 {0}。若要重試，請執行：",
        ja: "{0} にサインインしていません。やり直すには、次を実行します:",
        ko: "{0}에 로그인되어 있지 않습니다. 다시 시도하려면 다음을 실행하세요:",
        de: "Sie sind nicht bei {0} angemeldet. Um es erneut zu versuchen, führen Sie Folgendes aus:",
        fr: "Vous n’êtes pas connecté à {0}. Pour réessayer, exécutez :",
    }
    INSTALL_TOOL {
        en: "{0} requires {1}. To install it, run:",
        zh: "使用 {0} 需要安装 {1}。若要安装，请运行：",
        tw: "使用 {0} 需要安裝 {1}。若要安裝，請執行：",
        ja: "{0} には {1} が必要です。インストールするには、次を実行します:",
        ko: "{0}을(를) 사용하려면 {1}이(가) 필요합니다. 설치하려면 다음을 실행하세요:",
        de: "{0} benötigt {1}. Zum Installieren führen Sie Folgendes aus:",
        fr: "{0} nécessite {1}. Pour l’installer, exécutez :",
    }
    RUN_KEYS {
        en: "enter run · esc cancel", zh: "enter 运行 · esc 取消", tw: "enter 執行 · esc 取消", ja: "enter 実行 · esc キャンセル", ko: "enter 실행 · esc 취소", de: "enter ausführen · esc abbrechen", fr: "enter exécuter · esc annuler",
    }
    PASTE_KEY {
        en: "Enter API key", zh: "输入 API 密钥", tw: "輸入 API 金鑰", ja: "API キーを入力", ko: "API 키 입력", de: "API-Schlüssel eingeben", fr: "Saisir la clé API",
    }
    ADDRESS {
        en: "Address", zh: "地址", tw: "位址", ja: "アドレス", ko: "주소", de: "Adresse", fr: "Adresse",
    }
    KEY_OPTIONAL {
        en: "Only if the server requires one", zh: "仅在服务器要求时填写", tw: "僅在伺服器要求時填寫", ja: "サーバで必要な場合のみ", ko: "서버에서 요구하는 경우에만", de: "Nur, wenn der Server es verlangt", fr: "Uniquement si le serveur l’exige",
    }
    KEY_NEEDED {
        en: "Enter an API key.", zh: "请输入 API 密钥。", tw: "請輸入 API 金鑰。", ja: "API キーを入力してください。", ko: "API 키를 입력하세요.", de: "Geben Sie einen API-Schlüssel ein.", fr: "Saisissez une clé API.",
    }
    SAVED_BUT {
        en: "Saved, but couldn’t be verified: {0}",
        zh: "已保存，但无法验证：{0}",
        tw: "已儲存，但無法驗證：{0}",
        ja: "保存しましたが、確認できませんでした: {0}",
        ko: "저장했지만 확인할 수 없습니다: {0}",
        de: "Gesichert, konnte aber nicht überprüft werden: {0}",
        fr: "Enregistré, mais la vérification a échoué : {0}",
    }
    SIGN_IN_AGAIN {
        en: "Sign in again", zh: "重新登录", tw: "重新登入", ja: "もう一度サインイン", ko: "다시 로그인", de: "Erneut anmelden", fr: "Se reconnecter",
    }
    CHANGE_KEY {
        en: "Change key or address", zh: "更改密钥或地址", tw: "更改金鑰或位址", ja: "キーまたはアドレスを変更", ko: "키 또는 주소 변경", de: "Schlüssel oder Adresse ändern", fr: "Modifier la clé ou l’adresse",
    }
    REMOVE {
        en: "Remove account", zh: "移除账户", tw: "移除帳號", ja: "アカウントを削除", ko: "계정 제거", de: "Konto entfernen", fr: "Supprimer le compte",
    }
    LIST_KEYS {
        en: "↑↓ move · enter choose · esc done", zh: "↑↓ 移动 · enter 选择 · esc 完成", tw: "↑↓ 移動 · enter 選擇 · esc 完成", ja: "↑↓ 移動 · enter 選択 · esc 終わる", ko: "↑↓ 이동 · enter 선택 · esc 완료", de: "↑↓ bewegen · enter wählen · esc fertig", fr: "↑↓ déplacer · enter choisir · esc terminer",
    }
    FORM_KEYS {
        en: "enter next · esc back", zh: "enter 下一步 · esc 返回", tw: "enter 下一步 · esc 返回", ja: "enter 次へ · esc 戻る", ko: "enter 다음 · esc 뒤로", de: "enter weiter · esc zurück", fr: "enter suivant · esc retour",
    }
    FORM_END_KEYS {
        en: "enter done · esc back", zh: "enter 确定 · esc 返回", tw: "enter 確定 · esc 返回", ja: "enter 決定 · esc 戻る", ko: "enter 확인 · esc 뒤로", de: "enter fertig · esc zurück", fr: "enter valider · esc retour",
    }
    ESC_CANCELS {
        en: "esc cancel", zh: "esc 取消", tw: "esc 取消", ja: "esc キャンセル", ko: "esc 취소", de: "esc abbrechen", fr: "esc annuler",
    }

    // ─── The model ───
    MODEL {
        en: "Model", zh: "模型", tw: "模型", ja: "モデル", ko: "모델", de: "Modell", fr: "Modèle",
    }
    MODEL_KEYS {
        en: "↑↓ move · ←→ effort · enter select · esc cancel",
        zh: "↑↓ 移动 · ←→ 思考强度 · enter 选择 · esc 取消",
        tw: "↑↓ 移動 · ←→ 思考強度 · enter 選擇 · esc 取消",
        ja: "↑↓ 移動 · ←→ 思考レベル · enter 選択 · esc キャンセル",
        ko: "↑↓ 이동 · ←→ 추론 강도 · enter 선택 · esc 취소",
        de: "↑↓ bewegen · ←→ Denkaufwand · enter auswählen · esc abbrechen",
        fr: "↑↓ déplacer · ←→ réflexion · enter sélectionner · esc annuler",
    }
    MODEL_IS {
        en: "Model: {0}", zh: "模型：{0}", tw: "模型：{0}", ja: "モデル: {0}", ko: "모델: {0}", de: "Modell: {0}", fr: "Modèle : {0}",
    }
    AUTOMATIC {
        en: "Automatic", zh: "自动", tw: "自動", ja: "自動", ko: "자동", de: "Automatisch", fr: "Automatique",
    }
    NO_MODELS {
        en: "No AI account is connected. To add one, run deckclip login.",
        zh: "未连接 AI 账户。若要添加，请运行 deckclip login。",
        tw: "未連接 AI 帳號。若要加入，請執行 deckclip login。",
        ja: "AI アカウントが接続されていません。追加するには deckclip login を実行します。",
        ko: "연결된 AI 계정이 없습니다. 추가하려면 deckclip login을 실행하세요.",
        de: "Kein KI-Konto ist verbunden. Um eines hinzuzufügen, führen Sie deckclip login aus.",
        fr: "Aucun compte IA n’est connecté. Pour en ajouter un, exécutez deckclip login.",
    }

    // ─── Usage ───
    RESETS {
        en: "resets {0}", zh: "{0} 重置", tw: "{0} 重置", ja: "{0} にリセット", ko: "{0}에 초기화", de: "neu ab {0}", fr: "réinitialisé {0}",
    }
    NO_USAGE {
        en: "Usage isn’t available for the connected accounts.",
        zh: "已连接的账户不提供用量信息。",
        tw: "已連接的帳號不提供用量資訊。",
        ja: "接続済みのアカウントでは使用量を表示できません。",
        ko: "연결된 계정의 사용량을 볼 수 없습니다.",
        de: "Für die verbundenen Konten ist keine Nutzung verfügbar.",
        fr: "L’utilisation n’est pas disponible pour les comptes connectés.",
    }
}
