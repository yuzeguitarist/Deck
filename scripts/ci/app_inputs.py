"""Build inputs shared by app checks and Swift CodeQL."""

SYNC_ENGINE = ["DeckSync/Package.swift", "DeckSync/Sources/"]
APP = ["Config/", "Deck.xcodeproj/", "Deck/", "DeckAgent/", "DeckPluginRunner/", *SYNC_ENGINE]
