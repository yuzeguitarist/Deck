//! Texts of the commands for the clipboard history.

use super::texts;

texts! {
    SEARCHING {
        en: "Searching…", zh: "正在搜索…", tw: "正在搜尋…", ja: "検索中…", ko: "검색 중…", de: "Suche läuft …", fr: "Recherche…",
    }
    NOTHING_FOUND {
        en: "No results", zh: "没有结果", tw: "沒有結果", ja: "結果なし", ko: "결과 없음", de: "Keine Ergebnisse", fr: "Aucun résultat",
    }
    SEARCH_HERE {
        en: "Search, or enter a rule such as app:Safari",
        zh: "搜索，或输入 app:Safari 等规则",
        tw: "搜尋，或輸入 app:Safari 等規則",
        ja: "検索、または app:Safari などのルールを入力",
        ko: "검색하거나 app:Safari 같은 규칙 입력",
        de: "Suchen oder eine Regel wie app:Safari eingeben",
        fr: "Rechercher ou saisir une règle comme app:Safari",
    }
    HISTORY {
        en: "Clipboard history", zh: "剪贴板历史", tw: "剪貼板歷史", ja: "クリップボード履歴", ko: "클립보드 기록", de: "Zwischenablageverlauf", fr: "Historique du presse-papiers",
    }
    PICK_KEYS {
        en: "↑↓ move · enter choose · esc cancel",
        zh: "↑↓ 移动 · enter 选择 · esc 取消",
        tw: "↑↓ 移動 · enter 選擇 · esc 取消",
        ja: "↑↓ 移動 · enter 選択 · esc キャンセル",
        ko: "↑↓ 이동 · enter 선택 · esc 취소",
        de: "↑↓ bewegen · enter wählen · esc abbrechen",
        fr: "↑↓ déplacer · enter choisir · esc annuler",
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
        en: "Saved to history", zh: "已保存到历史", tw: "已儲存到歷史", ja: "履歴に保存しました", ko: "기록에 저장됨", de: "Im Verlauf gesichert", fr: "Enregistré dans l’historique",
    }
    CHANGED {
        en: "Items updated: {0}", zh: "已更新 {0} 条记录", tw: "已更新 {0} 則記錄", ja: "{0} 件を更新しました", ko: "항목 {0}개 업데이트됨", de: "Aktualisierte Einträge: {0}", fr: "Éléments mis à jour : {0}",
    }
    DELETE_QUESTION {
        en: "Delete {0} items? You can’t undo this action.",
        zh: "删除 {0} 条记录？此操作无法撤销。",
        tw: "刪除 {0} 則記錄？此操作無法還原。",
        ja: "{0} 件を削除しますか？この操作は取り消せません。",
        ko: "항목 {0}개를 삭제할까요? 이 작업은 실행 취소할 수 없습니다.",
        de: "{0} Einträge löschen? Diese Aktion kann nicht widerrufen werden.",
        fr: "Supprimer {0} éléments ? Cette action est irréversible.",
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
        en: "Items deleted: {0}", zh: "已删除 {0} 条记录", tw: "已刪除 {0} 則記錄", ja: "{0} 件を削除しました", ko: "항목 {0}개 삭제됨", de: "Gelöschte Einträge: {0}", fr: "Éléments supprimés : {0}",
    }
    PASTED {
        en: "Pasted", zh: "已粘贴", tw: "已貼上", ja: "ペーストしました", ko: "붙여넣음", de: "Eingesetzt", fr: "Collé",
    }
    TRANSFORMS {
        en: "Built-in transforms", zh: "内置转换", tw: "內建轉換", ja: "内蔵の変換", ko: "내장 변환", de: "Integrierte Umwandlungen", fr: "Transformations intégrées",
    }
    PLUGINS {
        en: "Script plugins", zh: "脚本插件", tw: "腳本外掛", ja: "スクリプトプラグイン", ko: "스크립트 플러그인", de: "Skript-Plug-ins", fr: "Plugins de script",
    }
    NO_SUCH_TRANSFORM {
        en: "Can’t find a transform or plugin named “{0}”. To see all of them, run deckclip transform.",
        zh: "找不到转换或插件“{0}”。若要查看全部，请运行 deckclip transform。",
        tw: "找不到轉換或外掛「{0}」。若要檢視全部，請執行 deckclip transform。",
        ja: "「{0}」という変換やプラグインが見つかりません。すべて表示するには deckclip transform を実行します。",
        ko: "‘{0}’ 변환 또는 플러그인을 찾을 수 없습니다. 모두 보려면 deckclip transform을 실행하세요.",
        de: "Die Umwandlung oder das Plug-in „{0}“ wurde nicht gefunden. Um alle anzuzeigen, führen Sie deckclip transform aus.",
        fr: "La transformation ou le plug-in « {0} » est introuvable. Pour tout afficher, exécutez deckclip transform.",
    }
}
