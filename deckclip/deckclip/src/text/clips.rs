//! Texts of the commands for the clipboard history.

use super::texts;

texts! {
    SEARCHING {
        en: "Searching…", zh: "正在搜索…", tw: "正在搜尋…", ja: "検索中…", ko: "검색 중…", de: "Suche läuft …", fr: "Recherche…",
    }
    NOTHING_FOUND {
        en: "Nothing found", zh: "没有找到", tw: "沒有找到", ja: "見つかりません", ko: "찾지 못했습니다", de: "Nichts gefunden", fr: "Aucun résultat",
    }
    SEARCH_HERE {
        en: "Search, also with rules such as app:Safari",
        zh: "输入关键词或 app:Safari 这类规则",
        tw: "輸入關鍵字或 app:Safari 這類規則",
        ja: "キーワードか、app:Safari のようなルールを入力",
        ko: "검색어나 app:Safari 같은 규칙을 입력하세요",
        de: "Suchen, auch mit Regeln wie app:Safari",
        fr: "Chercher, ou utiliser des règles comme app:Safari",
    }
    PICK_KEYS {
        en: "↑↓ move · ↵ choose · esc cancel",
        zh: "↑↓ 移动 · ↵ 选择 · esc 取消",
        tw: "↑↓ 移動 · ↵ 選擇 · esc 取消",
        ja: "↑↓ 移動 · ↵ 選択 · esc キャンセル",
        ko: "↑↓ 이동 · ↵ 선택 · esc 취소",
        de: "↑↓ bewegen · ↵ wählen · esc abbrechen",
        fr: "↑↓ déplacer · ↵ choisir · esc annuler",
    }
    IMAGE {
        en: "Image", zh: "图片", tw: "圖片", ja: "画像", ko: "이미지", de: "Bild", fr: "Image",
    }
    FILE {
        en: "File", zh: "文件", tw: "檔案", ja: "ファイル", ko: "파일", de: "Datei", fr: "Fichier",
    }
    COPIED {
        en: "Copied", zh: "已复制", tw: "已複製", ja: "コピーしました", ko: "복사됨", de: "Kopiert", fr: "Copié",
    }
    SAVED {
        en: "Saved in the history", zh: "已存进历史", tw: "已存進歷史", ja: "履歴に保存しました", ko: "기록에 저장됨", de: "Im Verlauf gesichert", fr: "Enregistré dans l’historique",
    }
    CHANGED {
        en: "Changed: {0}", zh: "已更新 {0} 条", tw: "已更新 {0} 則", ja: "{0} 件を変更しました", ko: "{0}개 변경됨", de: "Geändert: {0}", fr: "Modifiés : {0}",
    }
    DELETE_QUESTION {
        en: "Delete {0} clips? This cannot be undone.",
        zh: "删除 {0} 条记录？此操作无法撤销。",
        tw: "刪除 {0} 則記錄？此操作無法還原。",
        ja: "{0} 件を削除しますか？ 取り消せません。",
        ko: "항목 {0}개를 삭제할까요? 되돌릴 수 없습니다.",
        de: "{0} Einträge löschen? Das lässt sich nicht widerrufen.",
        fr: "Supprimer {0} éléments ? C’est irréversible.",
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
        en: "Deleted: {0}", zh: "已删除 {0} 条", tw: "已刪除 {0} 則", ja: "{0} 件を削除しました", ko: "{0}개 삭제됨", de: "Gelöscht: {0}", fr: "Supprimés : {0}",
    }
    PASTED {
        en: "Pasted", zh: "已粘贴", tw: "已貼上", ja: "ペーストしました", ko: "붙여넣음", de: "Eingesetzt", fr: "Collé",
    }
    TRANSFORMS {
        en: "Built-in", zh: "内置转换", tw: "內建轉換", ja: "内蔵の変換", ko: "내장 변환", de: "Eingebaut", fr: "Intégrées",
    }
    PLUGINS {
        en: "Script plugins", zh: "脚本插件", tw: "腳本外掛", ja: "スクリプトプラグイン", ko: "스크립트 플러그인", de: "Skript-Plugins", fr: "Plugins de script",
    }
    NO_SUCH_TRANSFORM {
        en: "There is no transform or plugin named {0}. deckclip transform lists them.",
        zh: "没有名为 {0} 的转换或插件。运行 deckclip transform 查看全部。",
        tw: "沒有名為 {0} 的轉換或外掛。執行 deckclip transform 檢視全部。",
        ja: "{0} という変換やプラグインはありません。deckclip transform で一覧を表示します。",
        ko: "{0}(이)라는 변환이나 플러그인이 없습니다. deckclip transform으로 목록을 볼 수 있습니다.",
        de: "Es gibt keine Umwandlung und kein Plugin namens {0}. deckclip transform listet alle auf.",
        fr: "Aucune transformation ni plugin ne s’appelle {0}. deckclip transform les liste.",
    }
}
