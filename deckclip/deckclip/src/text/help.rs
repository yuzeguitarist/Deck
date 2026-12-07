//! What `--help` says.

use super::texts;

texts! {
    ABOUT {
        en: "Deck in the terminal: clipboard history, AI chats and scripts.",
        zh: "终端里的 Deck：剪贴板历史、AI 对话和脚本。",
        tw: "終端機裡的 Deck：剪貼板歷史、AI 對話和腳本。",
        ja: "ターミナルで使う Deck: クリップボード履歴、AI チャット、スクリプト。",
        ko: "터미널에서 쓰는 Deck: 클립보드 기록, AI 대화, 스크립트.",
        de: "Deck im Terminal: Zwischenablageverlauf, KI-Chats und Skripte.",
        fr: "Deck dans le terminal : historique du presse-papiers, conversations IA et scripts.",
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
        en: "Examples:\n  deckclip                                  start a chat\n  deckclip -p \"what did I copy about taxes?\"  ask once and print the answer\n  git diff | deckclip -p \"write a commit message\" --copy\n  deckclip search \"app:Safari invoice\" --json | jq\n  deckclip pick | pbcopy                    choose a clip with the arrow keys",
        zh: "示例：\n  deckclip                                  开始对话\n  deckclip -p \"我最近复制过哪些报销信息？\"    问一次，打印回答\n  git diff | deckclip -p \"写一条提交说明\" --copy\n  deckclip search \"app:Safari 发票\" --json | jq\n  deckclip pick | pbcopy                    用方向键挑一条",
        tw: "範例：\n  deckclip                                  開始對話\n  deckclip -p \"我最近複製過哪些報帳資訊？\"    問一次，印出回答\n  git diff | deckclip -p \"寫一則提交說明\" --copy\n  deckclip search \"app:Safari 發票\" --json | jq\n  deckclip pick | pbcopy                    用方向鍵挑一則",
        ja: "例:\n  deckclip                                  チャットを始める\n  deckclip -p \"最近コピーした経費の情報は？\"   一度だけ質問して答えを表示\n  git diff | deckclip -p \"コミットメッセージを書いて\" --copy\n  deckclip search \"app:Safari 請求書\" --json | jq\n  deckclip pick | pbcopy                    矢印キーで 1 件選ぶ",
        ko: "예:\n  deckclip                                  대화 시작\n  deckclip -p \"최근에 복사한 정산 정보는?\"     한 번 묻고 답을 출력\n  git diff | deckclip -p \"커밋 메시지 써 줘\" --copy\n  deckclip search \"app:Safari 영수증\" --json | jq\n  deckclip pick | pbcopy                    방향키로 하나 고르기",
        de: "Beispiele:\n  deckclip                                  Chat beginnen\n  deckclip -p \"Was habe ich zu Steuern kopiert?\"  einmal fragen, Antwort ausgeben\n  git diff | deckclip -p \"Schreib eine Commit-Nachricht\" --copy\n  deckclip search \"app:Safari Rechnung\" --json | jq\n  deckclip pick | pbcopy                    einen Eintrag mit den Pfeiltasten wählen",
        fr: "Exemples :\n  deckclip                                  commencer une conversation\n  deckclip -p \"qu’ai-je copié sur les impôts ?\"  poser une question, afficher la réponse\n  git diff | deckclip -p \"écris un message de commit\" --copy\n  deckclip search \"app:Safari facture\" --json | jq\n  deckclip pick | pbcopy                    choisir un élément avec les flèches",
    }
    HELP {
        en: "Show this help",
        zh: "显示帮助",
        tw: "顯示輔助說明",
        ja: "ヘルプを表示",
        ko: "도움말 표시",
        de: "Diese Hilfe anzeigen",
        fr: "Afficher cette aide",
    }
    VERSION {
        en: "Show the version",
        zh: "显示版本",
        tw: "顯示版本",
        ja: "バージョンを表示",
        ko: "버전 표시",
        de: "Version anzeigen",
        fr: "Afficher la version",
    }
    JSON {
        en: "Print JSON, for scripts",
        zh: "输出 JSON，供脚本使用",
        tw: "輸出 JSON，供腳本使用",
        ja: "スクリプト向けに JSON で出力",
        ko: "스크립트용으로 JSON 출력",
        de: "JSON ausgeben, für Skripte",
        fr: "Afficher du JSON, pour les scripts",
    }
    PROMPT {
        en: "What to ask; starts a chat unless -p is given",
        zh: "要问的内容；不加 -p 时进入对话",
        tw: "要問的內容；不加 -p 時進入對話",
        ja: "質問。-p がなければチャットを始めます",
        ko: "물어볼 내용. -p가 없으면 대화를 시작합니다",
        de: "Die Frage; ohne -p beginnt ein Chat",
        fr: "La question ; sans -p, ouvre une conversation",
    }
    PRINT {
        en: "Answer once and exit; piped input is added to the prompt",
        zh: "回答一次就退出；管道传入的内容会附在提问后",
        tw: "回答一次就結束；管線傳入的內容會附在提問後",
        ja: "一度だけ答えて終了。パイプの入力は質問に添えられます",
        ko: "한 번 답하고 끝냅니다. 파이프 입력은 질문에 덧붙습니다",
        de: "Einmal antworten und beenden; Eingaben per Pipe kommen zur Frage dazu",
        fr: "Répondre une fois puis quitter ; l’entrée redirigée s’ajoute à la question",
    }
    CONTINUE {
        en: "Continue the newest chat",
        zh: "继续最近的对话",
        tw: "繼續最近的對話",
        ja: "最新のチャットを続ける",
        ko: "가장 최근 대화 이어가기",
        de: "Den neuesten Chat fortsetzen",
        fr: "Reprendre la conversation la plus récente",
    }
    RESUME {
        en: "Continue a chat by its id; without one, choose from a list",
        zh: "继续指定 ID 的对话；不写 ID 则从列表里选",
        tw: "繼續指定 ID 的對話；不寫 ID 則從列表裡選",
        ja: "ID でチャットを続ける。ID がなければ一覧から選びます",
        ko: "ID로 대화를 이어갑니다. ID가 없으면 목록에서 고릅니다",
        de: "Einen Chat anhand seiner ID fortsetzen; ohne ID aus einer Liste wählen",
        fr: "Reprendre une conversation par son identifiant ; sans lui, choisir dans une liste",
    }
    MODEL {
        en: "Model for this run, by id or part of its name",
        zh: "这次使用的模型，写 ID 或名称的一部分",
        tw: "這次使用的模型，寫 ID 或名稱的一部分",
        ja: "今回使うモデル。ID または名前の一部",
        ko: "이번에 쓸 모델. ID 또는 이름 일부",
        de: "Modell für diesen Aufruf, als ID oder Teil des Namens",
        fr: "Modèle pour cette exécution, par identifiant ou partie du nom",
    }
    EFFORT {
        en: "How hard the model thinks: low, medium, high… or auto",
        zh: "推理强度：low、medium、high… 或 auto",
        tw: "推理強度：low、medium、high… 或 auto",
        ja: "考える深さ: low、medium、high… または auto",
        ko: "생각의 깊이: low, medium, high… 또는 auto",
        de: "Denkaufwand: low, medium, high … oder auto",
        fr: "Effort de réflexion : low, medium, high… ou auto",
    }
    PERMISSIONS {
        en: "What the AI may do without asking",
        zh: "AI 可以不问就做的事",
        tw: "AI 可以不問就做的事",
        ja: "AI が確認せずにできること",
        ko: "AI가 묻지 않고 할 수 있는 일",
        de: "Was die KI ohne Rückfrage darf",
        fr: "Ce que l’IA peut faire sans demander",
    }
    YES {
        en: "Let the AI do everything without asking",
        zh: "所有操作都放行，不再询问",
        tw: "所有操作都放行，不再詢問",
        ja: "すべての操作を確認なしで許可",
        ko: "모든 작업을 묻지 않고 허용",
        de: "Alles ohne Rückfrage erlauben",
        fr: "Tout autoriser sans demander",
    }
    TOOLS {
        en: "Give the AI only these tools; an empty value gives it none",
        zh: "只给 AI 这些工具；留空则一个都不给",
        tw: "只給 AI 這些工具；留空則一個都不給",
        ja: "AI に渡すツールを限定。空なら何も渡しません",
        ko: "AI에게 이 도구만 줍니다. 비우면 아무것도 주지 않습니다",
        de: "Der KI nur diese Werkzeuge geben; leer gibt ihr keine",
        fr: "Ne donner à l’IA que ces outils ; une valeur vide n’en donne aucun",
    }
    SYSTEM {
        en: "Extra instructions for the AI",
        zh: "给 AI 的额外说明",
        tw: "給 AI 的額外說明",
        ja: "AI への追加の指示",
        ko: "AI에게 줄 추가 지시",
        de: "Zusätzliche Anweisungen für die KI",
        fr: "Instructions supplémentaires pour l’IA",
    }
    CLIP {
        en: "Attach a clip by its id, or @1 for the newest",
        zh: "附上一条剪贴板记录：写 ID，或用 @1 表示最新一条",
        tw: "附上一則剪貼板記錄：寫 ID，或用 @1 表示最新一則",
        ja: "項目を添付。ID、または最新なら @1",
        ko: "항목 첨부. ID 또는 가장 최근 것은 @1",
        de: "Einen Eintrag anhängen: seine ID oder @1 für den neuesten",
        fr: "Joindre un élément : son identifiant, ou @1 pour le plus récent",
    }
    FILE {
        en: "Attach a file: text, PDF, Word or a picture",
        zh: "附上文件：文本、PDF、Word 或图片",
        tw: "附上檔案：文字、PDF、Word 或圖片",
        ja: "ファイルを添付（テキスト、PDF、Word、画像）",
        ko: "파일 첨부: 텍스트, PDF, Word, 이미지",
        de: "Datei anhängen: Text, PDF, Word oder Bild",
        fr: "Joindre un fichier : texte, PDF, Word ou image",
    }
    OUTPUT {
        en: "How to print the answer; stream-json prints one event per line",
        zh: "回答的输出格式；stream-json 每行输出一个事件",
        tw: "回答的輸出格式；stream-json 每行輸出一個事件",
        ja: "答えの出力形式。stream-json は 1 行に 1 イベント",
        ko: "답변 출력 형식. stream-json은 한 줄에 이벤트 하나",
        de: "Ausgabeformat der Antwort; stream-json gibt pro Zeile ein Ereignis aus",
        fr: "Format de la réponse ; stream-json affiche un événement par ligne",
    }
    COPY_ANSWER {
        en: "Also put the answer on the clipboard",
        zh: "同时把回答复制到剪贴板",
        tw: "同時把回答複製到剪貼板",
        ja: "答えをクリップボードにもコピー",
        ko: "답변을 클립보드에도 복사",
        de: "Die Antwort auch in die Zwischenablage legen",
        fr: "Copier aussi la réponse dans le presse-papiers",
    }
    SAVE_ANSWER {
        en: "Also save the answer in Deck's history",
        zh: "同时把回答存进 Deck 历史",
        tw: "同時把回答存進 Deck 歷史",
        ja: "答えを Deck の履歴にも保存",
        ko: "답변을 Deck 기록에도 저장",
        de: "Die Antwort auch im Verlauf von Deck sichern",
        fr: "Enregistrer aussi la réponse dans l’historique de Deck",
    }
    BACKGROUND {
        en: "Let Deck answer in the background and exit at once",
        zh: "交给 Deck 在后台回答，命令立即返回",
        tw: "交給 Deck 在背景回答，指令立即返回",
        ja: "答えは Deck がバックグラウンドで作り、コマンドはすぐ終了",
        ko: "Deck이 백그라운드에서 답하고 명령은 바로 끝납니다",
        de: "Deck im Hintergrund antworten lassen und sofort beenden",
        fr: "Laisser Deck répondre en arrière-plan et quitter aussitôt",
    }
    NOTIFY {
        en: "Show a notification when the answer is there",
        zh: "回答完成时发通知",
        tw: "回答完成時發送通知",
        ja: "答えができたら通知",
        ko: "답변이 끝나면 알림",
        de: "Mitteilung anzeigen, sobald die Antwort da ist",
        fr: "Afficher une notification quand la réponse est prête",
    }
    QUIET {
        en: "Print the answer only, not what the AI is doing",
        zh: "只输出回答，不显示过程",
        tw: "只輸出回答，不顯示過程",
        ja: "途中経過を出さず、答えだけを表示",
        ko: "과정 없이 답변만 출력",
        de: "Nur die Antwort ausgeben, nicht den Ablauf",
        fr: "N’afficher que la réponse, pas les étapes",
    }
    BAD_CLIP_NAME {
        en: "use a clip's id, or @1 for the newest, @2 for the one before",
        zh: "请写记录的 ID，或用 @1 表示最新一条、@2 表示上一条",
        tw: "請寫記錄的 ID，或用 @1 表示最新一則、@2 表示上一則",
        ja: "項目の ID、または最新なら @1、その前なら @2 と書きます",
        ko: "항목의 ID를 쓰거나, 최신은 @1, 그 전은 @2로 쓰세요",
        de: "die ID eines Eintrags angeben, oder @1 für den neuesten, @2 für den davor",
        fr: "indiquez l’identifiant d’un élément, ou @1 pour le plus récent, @2 pour le précédent",
    }

    CMD_LIST {
        en: "List the newest clips",
        zh: "列出最近的剪贴板记录",
        tw: "列出最近的剪貼板記錄",
        ja: "最近の項目を一覧表示",
        ko: "최근 항목 나열",
        de: "Die neuesten Einträge auflisten",
        fr: "Lister les éléments les plus récents",
    }
    CMD_SEARCH {
        en: "Search the history; the panel's rules such as app: and type: work here too",
        zh: "搜索历史；面板里的 app:、type: 等规则同样可用",
        tw: "搜尋歷史；面板裡的 app:、type: 等規則同樣可用",
        ja: "履歴を検索。パネルの app: や type: も使えます",
        ko: "기록 검색. 패널의 app:, type: 규칙도 쓸 수 있습니다",
        de: "Den Verlauf durchsuchen; Regeln wie app: und type: gelten auch hier",
        fr: "Chercher dans l’historique ; les règles app:, type:… du panneau fonctionnent aussi",
    }
    CMD_GET {
        en: "Print a whole clip",
        zh: "输出一条记录的完整内容",
        tw: "輸出一則記錄的完整內容",
        ja: "項目の全文を出力",
        ko: "항목 전체 내용 출력",
        de: "Einen Eintrag vollständig ausgeben",
        fr: "Afficher un élément en entier",
    }
    CMD_PICK {
        en: "Choose a clip in the terminal and print it",
        zh: "在终端里挑一条记录并输出",
        tw: "在終端機裡挑一則記錄並輸出",
        ja: "ターミナルで項目を選んで出力",
        ko: "터미널에서 항목을 골라 출력",
        de: "Einen Eintrag im Terminal auswählen und ausgeben",
        fr: "Choisir un élément dans le terminal et l’afficher",
    }
    CMD_COPY {
        en: "Put a clip back on the clipboard",
        zh: "把一条记录放回剪贴板",
        tw: "把一則記錄放回剪貼板",
        ja: "項目をクリップボードに戻す",
        ko: "항목을 클립보드로 되돌리기",
        de: "Einen Eintrag wieder in die Zwischenablage legen",
        fr: "Remettre un élément dans le presse-papiers",
    }
    CMD_WRITE {
        en: "Save text in the history",
        zh: "把文本存进历史",
        tw: "把文字存進歷史",
        ja: "テキストを履歴に保存",
        ko: "텍스트를 기록에 저장",
        de: "Text im Verlauf sichern",
        fr: "Enregistrer du texte dans l’historique",
    }
    CMD_READ {
        en: "Print the newest clip",
        zh: "输出最新一条记录",
        tw: "輸出最新一則記錄",
        ja: "最新の項目を出力",
        ko: "가장 최근 항목 출력",
        de: "Den neuesten Eintrag ausgeben",
        fr: "Afficher l’élément le plus récent",
    }
    CMD_WATCH {
        en: "Print every new clip as it is copied",
        zh: "持续输出新复制的内容",
        tw: "持續輸出新複製的內容",
        ja: "コピーされるたびに出力",
        ko: "복사할 때마다 새 항목 출력",
        de: "Jeden neuen Eintrag ausgeben, sobald er kopiert wird",
        fr: "Afficher chaque nouvel élément dès qu’il est copié",
    }
    CMD_TAG {
        en: "Give clips a tag or a title",
        zh: "给记录加标签或标题",
        tw: "為記錄加上標籤或標題",
        ja: "項目にタグやタイトルを付ける",
        ko: "항목에 태그나 제목 붙이기",
        de: "Einträgen einen Tag oder Titel geben",
        fr: "Donner une étiquette ou un titre à des éléments",
    }
    CMD_TAGS {
        en: "List the tags",
        zh: "列出标签",
        tw: "列出標籤",
        ja: "タグを一覧表示",
        ko: "태그 나열",
        de: "Tags auflisten",
        fr: "Lister les étiquettes",
    }
    CMD_DELETE {
        en: "Delete clips",
        zh: "删除记录",
        tw: "刪除記錄",
        ja: "項目を削除",
        ko: "항목 삭제",
        de: "Einträge löschen",
        fr: "Supprimer des éléments",
    }
    CMD_PASTE {
        en: "Paste one of the panel's first nine clips into the app in front",
        zh: "把面板前九条中的一条粘贴到当前 App",
        tw: "把面板前九則中的一則貼到目前的 App",
        ja: "パネルの最初の 9 件から前面の App にペースト",
        ko: "패널의 처음 아홉 개 중 하나를 앞에 있는 앱에 붙여넣기",
        de: "Einen der ersten neun Einträge des Panels in die vordere App einsetzen",
        fr: "Coller l’un des neuf premiers éléments du panneau dans l’app au premier plan",
    }
    CMD_TRANSFORM {
        en: "Convert text with a built-in transform or a script plugin",
        zh: "用内置转换或脚本插件处理文本",
        tw: "用內建轉換或腳本外掛處理文字",
        ja: "内蔵の変換やスクリプトプラグインでテキストを変換",
        ko: "내장 변환이나 스크립트 플러그인으로 텍스트 변환",
        de: "Text mit einer eingebauten Umwandlung oder einem Skript-Plugin umwandeln",
        fr: "Convertir du texte avec une transformation intégrée ou un plugin",
    }
    CMD_PANEL {
        en: "Show or hide Deck's panel",
        zh: "显示或隐藏 Deck 面板",
        tw: "顯示或隱藏 Deck 面板",
        ja: "Deck のパネルを表示/非表示",
        ko: "Deck 패널 표시/숨기기",
        de: "Das Panel von Deck ein- oder ausblenden",
        fr: "Afficher ou masquer le panneau de Deck",
    }
    CMD_PANEL_TOGGLE {
        en: "Show the panel, or hide it",
        zh: "显示面板，已显示则隐藏",
        tw: "顯示面板，已顯示則隱藏",
        ja: "パネルを表示、表示中なら隠す",
        ko: "패널 표시, 이미 보이면 숨기기",
        de: "Das Panel einblenden oder ausblenden",
        fr: "Afficher le panneau, ou le masquer",
    }
    CMD_CHAT {
        en: "Chat with the AI (the same as deckclip alone)",
        zh: "和 AI 对话（直接运行 deckclip 也一样）",
        tw: "和 AI 對話（直接執行 deckclip 也一樣）",
        ja: "AI とチャット（deckclip だけでも同じ）",
        ko: "AI와 대화 (deckclip만 실행해도 같음)",
        de: "Mit der KI chatten (wie deckclip allein)",
        fr: "Discuter avec l’IA (comme deckclip seul)",
    }
    CMD_CHATS {
        en: "List, read, wait for or delete AI chats",
        zh: "查看、等待或删除 AI 对话",
        tw: "檢視、等待或刪除 AI 對話",
        ja: "AI チャットの一覧、表示、待機、削除",
        ko: "AI 대화 나열, 읽기, 기다리기, 삭제",
        de: "KI-Chats auflisten, lesen, abwarten oder löschen",
        fr: "Lister, lire, attendre ou supprimer des conversations IA",
    }
    CMD_CHATS_LIST {
        en: "List chats, newest first",
        zh: "列出对话，最新的在前",
        tw: "列出對話，最新的在前",
        ja: "新しい順にチャットを一覧表示",
        ko: "최신순으로 대화 나열",
        de: "Chats auflisten, die neuesten zuerst",
        fr: "Lister les conversations, les plus récentes d’abord",
    }
    CMD_CHATS_SHOW {
        en: "Print a chat",
        zh: "输出一个对话",
        tw: "輸出一個對話",
        ja: "チャットを出力",
        ko: "대화 출력",
        de: "Einen Chat ausgeben",
        fr: "Afficher une conversation",
    }
    CMD_CHATS_WAIT {
        en: "Wait for the answer to a background question and print it",
        zh: "等待后台提问的回答并输出",
        tw: "等待背景提問的回答並輸出",
        ja: "バックグラウンドの質問の答えを待って出力",
        ko: "백그라운드 질문의 답을 기다렸다가 출력",
        de: "Auf die Antwort einer Hintergrundfrage warten und sie ausgeben",
        fr: "Attendre la réponse à une question en arrière-plan et l’afficher",
    }
    CMD_CHATS_STOP {
        en: "Stop the answer being written",
        zh: "停止正在生成的回答",
        tw: "停止正在產生的回答",
        ja: "作成中の答えを止める",
        ko: "작성 중인 답변 멈추기",
        de: "Die laufende Antwort anhalten",
        fr: "Arrêter la réponse en cours",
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
        en: "Connect an AI subscription, an API key or a local model",
        zh: "连接 AI 订阅、API Key 或本地模型",
        tw: "連接 AI 訂閱、API Key 或本機模型",
        ja: "AI のサブスクリプション、API キー、ローカルモデルを接続",
        ko: "AI 구독, API 키, 로컬 모델 연결",
        de: "Ein KI-Abo, einen API-Schlüssel oder ein lokales Modell verbinden",
        fr: "Connecter un abonnement IA, une clé API ou un modèle local",
    }
    CMD_LOGOUT {
        en: "Remove an AI account from Deck",
        zh: "从 Deck 移除一个 AI 账户",
        tw: "從 Deck 移除一個 AI 帳號",
        ja: "AI アカウントを Deck から削除",
        ko: "Deck에서 AI 계정 제거",
        de: "Ein KI-Konto aus Deck entfernen",
        fr: "Retirer un compte IA de Deck",
    }
    CMD_MODEL {
        en: "Show or change the model, for the terminal and the app",
        zh: "查看或切换模型，终端和 App 同步生效",
        tw: "檢視或切換模型，終端機和 App 同步生效",
        ja: "モデルの表示と変更。ターミナルと App の両方に反映",
        ko: "모델 보기/변경. 터미널과 앱에 함께 적용",
        de: "Das Modell anzeigen oder wechseln, für Terminal und App",
        fr: "Afficher ou changer le modèle, dans le terminal et dans l’app",
    }
    CMD_USAGE {
        en: "Show how much of each AI plan is used",
        zh: "查看各个 AI 订阅的用量",
        tw: "檢視各個 AI 訂閱的用量",
        ja: "各 AI プランの使用量を表示",
        ko: "각 AI 요금제 사용량 표시",
        de: "Anzeigen, wie viel von jedem KI-Abo verbraucht ist",
        fr: "Afficher la consommation de chaque abonnement IA",
    }
    CMD_AI {
        en: "Earlier forms of deckclip -p",
        zh: "deckclip -p 的早期写法",
        tw: "deckclip -p 的早期寫法",
        ja: "deckclip -p の以前の書き方",
        ko: "deckclip -p의 이전 형태",
        de: "Frühere Formen von deckclip -p",
        fr: "Anciennes formes de deckclip -p",
    }
    CMD_AI_RUN {
        en: "Run a prompt",
        zh: "执行一条提示词",
        tw: "執行一則提示詞",
        ja: "プロンプトを実行",
        ko: "프롬프트 실행",
        de: "Eine Anweisung ausführen",
        fr: "Exécuter une consigne",
    }
    CMD_AI_SEARCH {
        en: "Let the AI search the history",
        zh: "让 AI 搜索历史",
        tw: "讓 AI 搜尋歷史",
        ja: "AI に履歴を検索させる",
        ko: "AI에게 기록 검색 맡기기",
        de: "Die KI den Verlauf durchsuchen lassen",
        fr: "Laisser l’IA chercher dans l’historique",
    }
    CMD_AI_TRANSFORM {
        en: "Let the AI rewrite text",
        zh: "让 AI 改写文本",
        tw: "讓 AI 改寫文字",
        ja: "AI にテキストを書き換えさせる",
        ko: "AI에게 텍스트 다시 쓰기 맡기기",
        de: "Text von der KI umschreiben lassen",
        fr: "Laisser l’IA réécrire du texte",
    }
    CMD_MCP {
        en: "Connect Deck to AI apps that speak MCP",
        zh: "把 Deck 接入支持 MCP 的 AI App",
        tw: "把 Deck 接入支援 MCP 的 AI App",
        ja: "MCP 対応の AI App に Deck をつなぐ",
        ko: "MCP를 쓰는 AI 앱에 Deck 연결",
        de: "Deck mit KI-Apps verbinden, die MCP sprechen",
        fr: "Connecter Deck aux apps IA compatibles MCP",
    }
    CMD_MCP_SERVE {
        en: "Run the MCP server over standard input and output",
        zh: "通过标准输入输出运行 MCP 服务",
        tw: "透過標準輸入輸出執行 MCP 服務",
        ja: "標準入出力で MCP サーバを実行",
        ko: "표준 입출력으로 MCP 서버 실행",
        de: "Den MCP-Server über Standardein- und -ausgabe betreiben",
        fr: "Lancer le serveur MCP sur l’entrée et la sortie standard",
    }
    CMD_MCP_AGENT {
        en: "Run the MCP server the agent of a Deck chat uses",
        zh: "运行 Deck 对话中 agent 使用的 MCP 服务",
        tw: "執行 Deck 對話中 agent 使用的 MCP 服務",
        ja: "Deck のチャットのエージェントが使う MCP サーバを実行",
        ko: "Deck 대화의 에이전트가 쓰는 MCP 서버 실행",
        de: "Den MCP-Server für den Agenten eines Deck-Chats betreiben",
        fr: "Lancer le serveur MCP de l’agent d’une conversation Deck",
    }
    CMD_MCP_TOOLS {
        en: "List the tools and their parameters",
        zh: "列出工具和参数",
        tw: "列出工具和參數",
        ja: "ツールとパラメータを一覧表示",
        ko: "도구와 매개변수 나열",
        de: "Werkzeuge und ihre Parameter auflisten",
        fr: "Lister les outils et leurs paramètres",
    }
    CMD_MCP_DOCTOR {
        en: "Check the connection and the configuration of each app",
        zh: "检查连接和各个 App 的配置",
        tw: "檢查連線和各個 App 的設定",
        ja: "接続と各 App の設定を確認",
        ko: "연결과 각 앱의 설정 확인",
        de: "Verbindung und Konfiguration jeder App prüfen",
        fr: "Vérifier la connexion et la configuration de chaque app",
    }
    CMD_MCP_CLEANUP {
        en: "Stop MCP servers that were left running",
        zh: "结束遗留的 MCP 服务进程",
        tw: "結束遺留的 MCP 服務程序",
        ja: "残ったままの MCP サーバを終了",
        ko: "남아 있는 MCP 서버 종료",
        de: "Übrig gebliebene MCP-Server beenden",
        fr: "Arrêter les serveurs MCP restés en marche",
    }
    CMD_MCP_SETUP {
        en: "Print or write an app's configuration",
        zh: "输出或写入某个 App 的配置",
        tw: "輸出或寫入某個 App 的設定",
        ja: "App の設定を出力、または書き込む",
        ko: "앱 설정 출력 또는 쓰기",
        de: "Die Konfiguration einer App ausgeben oder schreiben",
        fr: "Afficher ou écrire la configuration d’une app",
    }
    CMD_COMPLETION {
        en: "Print a completion script for your shell",
        zh: "输出 shell 补全脚本",
        tw: "輸出 shell 自動補完腳本",
        ja: "シェルの補完スクリプトを出力",
        ko: "셸 자동 완성 스크립트 출력",
        de: "Ein Vervollständigungsskript für die Shell ausgeben",
        fr: "Afficher un script de complétion pour votre shell",
    }
    CMD_HEALTH {
        en: "Check the connection to Deck",
        zh: "检查与 Deck 的连接",
        tw: "檢查與 Deck 的連線",
        ja: "Deck との接続を確認",
        ko: "Deck 연결 확인",
        de: "Die Verbindung zu Deck prüfen",
        fr: "Vérifier la connexion à Deck",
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
        en: "Explain a command",
        zh: "查看某个命令的帮助",
        tw: "檢視某個指令的說明",
        ja: "コマンドのヘルプを表示",
        ko: "명령 도움말 보기",
        de: "Einen Befehl erklären",
        fr: "Expliquer une commande",
    }

    LIMIT {
        en: "At most this many",
        zh: "最多输出多少条",
        tw: "最多輸出多少則",
        ja: "最大件数",
        ko: "최대 개수",
        de: "Höchstens so viele",
        fr: "Nombre maximal",
    }
    TEMPLATE {
        en: "Print each clip this way: {id} {type} {app} {time} {date} {title} {text} {line}",
        zh: "自定义每条的输出：{id} {type} {app} {time} {date} {title} {text} {line}",
        tw: "自訂每則的輸出：{id} {type} {app} {time} {date} {title} {text} {line}",
        ja: "1 件ごとの出力形式: {id} {type} {app} {time} {date} {title} {text} {line}",
        ko: "항목마다 출력할 형식: {id} {type} {app} {time} {date} {title} {text} {line}",
        de: "Jeden Eintrag so ausgeben: {id} {type} {app} {time} {date} {title} {text} {line}",
        fr: "Format de chaque élément : {id} {type} {app} {time} {date} {title} {text} {line}",
    }
    NUL {
        en: "Print whole texts, each ended by a NUL character, for xargs -0",
        zh: "输出完整内容，以 NUL 字符分隔，便于 xargs -0",
        tw: "輸出完整內容，以 NUL 字元分隔，便於 xargs -0",
        ja: "全文を NUL 文字区切りで出力（xargs -0 向け）",
        ko: "전체 내용을 NUL 문자로 구분해 출력 (xargs -0용)",
        de: "Ganze Texte ausgeben, je mit einem NUL-Zeichen beendet, für xargs -0",
        fr: "Afficher les textes entiers, séparés par un caractère NUL, pour xargs -0",
    }
    FILTER_TYPE {
        en: "Only this type: text, url, code, image, file, color, lan",
        zh: "只看这种类型：text、url、code、image、file、color、lan",
        tw: "只看這種類型：text、url、code、image、file、color、lan",
        ja: "この種類だけ: text、url、code、image、file、color、lan",
        ko: "이 종류만: text, url, code, image, file, color, lan",
        de: "Nur diese Art: text, url, code, image, file, color, lan",
        fr: "Seulement ce type : text, url, code, image, file, color, lan",
    }
    FILTER_APP {
        en: "Only clips copied in this app",
        zh: "只看从这个 App 复制的内容",
        tw: "只看從這個 App 複製的內容",
        ja: "この App でコピーしたものだけ",
        ko: "이 앱에서 복사한 것만",
        de: "Nur was in dieser App kopiert wurde",
        fr: "Seulement ce qui a été copié dans cette app",
    }
    FILTER_DATE {
        en: "Only from this time: today, yesterday, 7d, 2026-12-01",
        zh: "只看这段时间：today、yesterday、7d、2026-12-01",
        tw: "只看這段時間：today、yesterday、7d、2026-12-01",
        ja: "この期間だけ: today、yesterday、7d、2026-12-01",
        ko: "이 기간만: today, yesterday, 7d, 2026-12-01",
        de: "Nur aus dieser Zeit: today, yesterday, 7d, 2026-12-01",
        fr: "Seulement cette période : today, yesterday, 7d, 2026-12-01",
    }
    FILTER_LANG {
        en: "Only code in this language",
        zh: "只看这种语言的代码",
        tw: "只看這種語言的程式碼",
        ja: "この言語のコードだけ",
        ko: "이 언어의 코드만",
        de: "Nur Code in dieser Sprache",
        fr: "Seulement le code dans ce langage",
    }
    BEFORE {
        en: "Start after this clip, to page through the history",
        zh: "从这条之后开始，用于翻页",
        tw: "從這則之後開始，用於翻頁",
        ja: "この項目の次から。ページ送りに",
        ko: "이 항목 다음부터. 페이지 넘기기용",
        de: "Nach diesem Eintrag beginnen, zum Blättern",
        fr: "Commencer après cet élément, pour parcourir l’historique",
    }
    QUERY {
        en: "What to search for",
        zh: "搜索内容",
        tw: "搜尋內容",
        ja: "検索する内容",
        ko: "검색할 내용",
        de: "Wonach gesucht wird",
        fr: "Ce qu’il faut chercher",
    }
    SEARCH_MODE {
        en: "How to search; semantic goes by meaning",
        zh: "搜索方式；semantic 按语义搜索",
        tw: "搜尋方式；semantic 依語意搜尋",
        ja: "検索方法。semantic は意味で検索",
        ko: "검색 방식. semantic은 의미로 검색",
        de: "Wie gesucht wird; semantic geht nach der Bedeutung",
        fr: "Façon de chercher ; semantic cherche par le sens",
    }
    CLIP_NAME {
        en: "A clip's id, or @1 for the newest, @2 for the one before",
        zh: "记录的 ID；@1 表示最新一条，@2 表示上一条",
        tw: "記錄的 ID；@1 表示最新一則，@2 表示上一則",
        ja: "項目の ID。最新は @1、その前は @2",
        ko: "항목의 ID. 최신은 @1, 그 전은 @2",
        de: "ID eines Eintrags, oder @1 für den neuesten, @2 für den davor",
        fr: "Identifiant d’un élément, ou @1 pour le plus récent, @2 pour le précédent",
    }
    CLIP_NAMES {
        en: "Clips by id, or @1 for the newest",
        zh: "一条或多条记录的 ID；@1 表示最新一条",
        tw: "一則或多則記錄的 ID；@1 表示最新一則",
        ja: "項目の ID（複数可）。最新は @1",
        ko: "항목 ID (여러 개 가능). 최신은 @1",
        de: "Einträge als ID, oder @1 für den neuesten",
        fr: "Éléments par identifiant, ou @1 pour le plus récent",
    }
    SAVE_TO {
        en: "Write to this file; pictures are saved as they are",
        zh: "写入这个文件；图片按原样保存",
        tw: "寫入這個檔案；圖片按原樣儲存",
        ja: "このファイルに書き出す。画像はそのまま保存",
        ko: "이 파일에 쓰기. 이미지는 그대로 저장",
        de: "In diese Datei schreiben; Bilder werden unverändert gesichert",
        fr: "Écrire dans ce fichier ; les images sont enregistrées telles quelles",
    }
    PICK_QUERY {
        en: "Search for this first",
        zh: "先按这个搜索",
        tw: "先按這個搜尋",
        ja: "最初に検索する内容",
        ko: "처음에 검색할 내용",
        de: "Zuerst danach suchen",
        fr: "Chercher d’abord ceci",
    }
    PICK_COPY {
        en: "Copy the clip instead of printing it",
        zh: "复制选中的记录，不输出",
        tw: "複製選取的記錄，不輸出",
        ja: "出力せずにコピー",
        ko: "출력하지 않고 복사",
        de: "Den Eintrag kopieren statt ausgeben",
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
        en: "The text; read from standard input when left out",
        zh: "文本内容；不写则从标准输入读取",
        tw: "文字內容；不寫則從標準輸入讀取",
        ja: "テキスト。省略すると標準入力から読み込み",
        ko: "텍스트. 생략하면 표준 입력에서 읽습니다",
        de: "Der Text; ohne Angabe aus der Standardeingabe",
        fr: "Le texte ; lu sur l’entrée standard s’il est omis",
    }
    TAG_NAME {
        en: "A tag by its name, made if there is none",
        zh: "标签名称，没有就新建",
        tw: "標籤名稱，沒有就新增",
        ja: "タグの名前。なければ作成",
        ko: "태그 이름. 없으면 새로 만듭니다",
        de: "Name eines Tags; fehlt er, wird er angelegt",
        fr: "Nom d’une étiquette, créée si elle n’existe pas",
    }
    CLIP_TITLE {
        en: "A title for the clip",
        zh: "记录的标题",
        tw: "記錄的標題",
        ja: "項目のタイトル",
        ko: "항목 제목",
        de: "Ein Titel für den Eintrag",
        fr: "Un titre pour l’élément",
    }
    WRITE_COPY {
        en: "Also put it on the clipboard",
        zh: "同时复制到剪贴板",
        tw: "同時複製到剪貼板",
        ja: "クリップボードにもコピー",
        ko: "클립보드에도 복사",
        de: "Auch in die Zwischenablage legen",
        fr: "Le mettre aussi dans le presse-papiers",
    }
    RAW {
        en: "Do not apply smart rules",
        zh: "不经过智能规则",
        tw: "不經過智慧型規則",
        ja: "スマートルールを適用しない",
        ko: "스마트 규칙을 적용하지 않음",
        de: "Keine Smart-Regeln anwenden",
        fr: "Ne pas appliquer les règles intelligentes",
    }
    DELETE_YES {
        en: "Do not ask first",
        zh: "不再确认，直接删除",
        tw: "不再確認，直接刪除",
        ja: "確認せずに削除",
        ko: "확인 없이 삭제",
        de: "Nicht nachfragen",
        fr: "Ne pas demander confirmation",
    }
    PASTE_INDEX {
        en: "Number of the clip in the panel, 1 to 9",
        zh: "面板里的序号，1 到 9",
        tw: "面板裡的序號，1 到 9",
        ja: "パネルでの番号（1〜9）",
        ko: "패널의 번호, 1에서 9",
        de: "Nummer des Eintrags im Panel, 1 bis 9",
        fr: "Numéro de l’élément dans le panneau, de 1 à 9",
    }
    PASTE_TARGET {
        en: "Paste into this app",
        zh: "粘贴到指定 App",
        tw: "貼到指定 App",
        ja: "この App にペースト",
        ko: "이 앱에 붙여넣기",
        de: "In diese App einsetzen",
        fr: "Coller dans cette app",
    }
    TRANSFORM_NAME {
        en: "Name of a transform or plugin; without one, all are listed",
        zh: "转换或插件的名称；不写则列出全部",
        tw: "轉換或外掛的名稱；不寫則列出全部",
        ja: "変換またはプラグインの名前。省略するとすべて表示",
        ko: "변환이나 플러그인 이름. 생략하면 모두 나열",
        de: "Name einer Umwandlung oder eines Plugins; ohne Angabe werden alle aufgelistet",
        fr: "Nom d’une transformation ou d’un plugin ; sans lui, tous sont listés",
    }
    TRANSFORM_TEXT {
        en: "The text; read from standard input when left out",
        zh: "要处理的文本；不写则从标准输入读取",
        tw: "要處理的文字；不寫則從標準輸入讀取",
        ja: "テキスト。省略すると標準入力から読み込み",
        ko: "텍스트. 생략하면 표준 입력에서 읽습니다",
        de: "Der Text; ohne Angabe aus der Standardeingabe",
        fr: "Le texte ; lu sur l’entrée standard s’il est omis",
    }
    CHATS_QUERY {
        en: "Only chats that contain this",
        zh: "只看包含这些内容的对话",
        tw: "只看包含這些內容的對話",
        ja: "この内容を含むチャットだけ",
        ko: "이 내용이 있는 대화만",
        de: "Nur Chats, die das enthalten",
        fr: "Seulement les conversations qui contiennent ceci",
    }
    CHAT_NAME {
        en: "A chat's id or its beginning, or last for the newest",
        zh: "对话 ID 或其开头；last 表示最近的对话",
        tw: "對話 ID 或其開頭；last 表示最近的對話",
        ja: "チャットの ID またはその先頭。最新は last",
        ko: "대화 ID 또는 앞부분. 최신은 last",
        de: "ID eines Chats oder ihr Anfang, oder last für den neuesten",
        fr: "Identifiant d’une conversation ou son début, ou last pour la plus récente",
    }
    CHAT_TITLE {
        en: "The new title",
        zh: "新标题",
        tw: "新標題",
        ja: "新しいタイトル",
        ko: "새 제목",
        de: "Der neue Titel",
        fr: "Le nouveau titre",
    }
    ACCOUNT {
        en: "claude, chatgpt, cursor, gemini, anthropic, openai, openrouter or local",
        zh: "claude、chatgpt、cursor、gemini、anthropic、openai、openrouter 或 local",
        tw: "claude、chatgpt、cursor、gemini、anthropic、openai、openrouter 或 local",
        ja: "claude、chatgpt、cursor、gemini、anthropic、openai、openrouter、local のいずれか",
        ko: "claude, chatgpt, cursor, gemini, anthropic, openai, openrouter, local 중 하나",
        de: "claude, chatgpt, cursor, gemini, anthropic, openai, openrouter oder local",
        fr: "claude, chatgpt, cursor, gemini, anthropic, openai, openrouter ou local",
    }
    KEY_FROM_STDIN {
        en: "Read the API key from standard input",
        zh: "从标准输入读取 API Key",
        tw: "從標準輸入讀取 API Key",
        ja: "API キーを標準入力から読み込む",
        ko: "API 키를 표준 입력에서 읽기",
        de: "Den API-Schlüssel aus der Standardeingabe lesen",
        fr: "Lire la clé API sur l’entrée standard",
    }
    BASE_URL {
        en: "Address of the API or the local server",
        zh: "API 或本地服务的地址",
        tw: "API 或本機服務的位址",
        ja: "API またはローカルサーバのアドレス",
        ko: "API 또는 로컬 서버 주소",
        de: "Adresse der API oder des lokalen Servers",
        fr: "Adresse de l’API ou du serveur local",
    }
    LOCAL_CLIENT {
        en: "The local server: ollama, lmStudio or openAICompatible",
        zh: "本地服务：ollama、lmStudio 或 openAICompatible",
        tw: "本機服務：ollama、lmStudio 或 openAICompatible",
        ja: "ローカルサーバ: ollama、lmStudio、openAICompatible",
        ko: "로컬 서버: ollama, lmStudio, openAICompatible",
        de: "Der lokale Server: ollama, lmStudio oder openAICompatible",
        fr: "Le serveur local : ollama, lmStudio ou openAICompatible",
    }
    LOGIN_STATUS {
        en: "Only show the accounts",
        zh: "只显示账户状态",
        tw: "只顯示帳號狀態",
        ja: "アカウントの状態だけを表示",
        ko: "계정 상태만 표시",
        de: "Nur die Konten anzeigen",
        fr: "Afficher seulement les comptes",
    }
    MODEL_NAME {
        en: "The model's id or part of its name; default follows the account's newest",
        zh: "模型 ID 或名称的一部分；default 跟随账户的最新模型",
        tw: "模型 ID 或名稱的一部分；default 跟隨帳號的最新模型",
        ja: "モデルの ID または名前の一部。default はアカウントの最新モデル",
        ko: "모델 ID 또는 이름 일부. default는 계정의 최신 모델",
        de: "ID des Modells oder Teil des Namens; default folgt dem neuesten des Kontos",
        fr: "Identifiant du modèle ou partie du nom ; default suit le plus récent du compte",
    }
    MODEL_LIST {
        en: "List the models of the connected accounts",
        zh: "列出已连接账户的模型",
        tw: "列出已連接帳號的模型",
        ja: "接続済みアカウントのモデルを一覧表示",
        ko: "연결된 계정의 모델 나열",
        de: "Die Modelle der verbundenen Konten auflisten",
        fr: "Lister les modèles des comptes connectés",
    }
    AI_TEXT {
        en: "Text to work on; read from standard input when left out",
        zh: "要处理的文本；不写则从标准输入读取",
        tw: "要處理的文字；不寫則從標準輸入讀取",
        ja: "対象のテキスト。省略すると標準入力から読み込み",
        ko: "처리할 텍스트. 생략하면 표준 입력에서 읽습니다",
        de: "Zu bearbeitender Text; ohne Angabe aus der Standardeingabe",
        fr: "Texte à traiter ; lu sur l’entrée standard s’il est omis",
    }
    MCP_CLIENT {
        en: "The app to configure",
        zh: "要配置的 App",
        tw: "要設定的 App",
        ja: "設定する App",
        ko: "설정할 앱",
        de: "Die einzurichtende App",
        fr: "L’app à configurer",
    }
    MCP_WRITE {
        en: "Write to the app's configuration file",
        zh: "写入 App 的配置文件",
        tw: "寫入 App 的設定檔",
        ja: "App の設定ファイルに書き込む",
        ko: "앱 설정 파일에 쓰기",
        de: "In die Konfigurationsdatei der App schreiben",
        fr: "Écrire dans le fichier de configuration de l’app",
    }
    MCP_PATH {
        en: "Another configuration file",
        zh: "使用其他配置文件",
        tw: "使用其他設定檔",
        ja: "別の設定ファイル",
        ko: "다른 설정 파일",
        de: "Eine andere Konfigurationsdatei",
        fr: "Un autre fichier de configuration",
    }
    MCP_COMMAND {
        en: "The command that starts deckclip",
        zh: "启动 deckclip 的命令",
        tw: "啟動 deckclip 的指令",
        ja: "deckclip を起動するコマンド",
        ko: "deckclip을 시작하는 명령",
        de: "Der Befehl, der deckclip startet",
        fr: "La commande qui lance deckclip",
    }
    MCP_IDLE_HOURS {
        en: "Stop servers that have run longer than this many hours",
        zh: "结束运行超过这么多小时的服务",
        tw: "結束執行超過這麼多小時的服務",
        ja: "この時間を超えて動いているサーバを終了",
        ko: "이 시간보다 오래 실행된 서버 종료",
        de: "Server beenden, die länger als so viele Stunden laufen",
        fr: "Arrêter les serveurs en marche depuis plus de tant d’heures",
    }
    MCP_DRY_RUN {
        en: "Only show what would be stopped",
        zh: "只显示将要结束的进程",
        tw: "只顯示將要結束的程序",
        ja: "終了する対象を表示するだけ",
        ko: "종료할 대상만 표시",
        de: "Nur zeigen, was beendet würde",
        fr: "Montrer seulement ce qui serait arrêté",
    }
}
