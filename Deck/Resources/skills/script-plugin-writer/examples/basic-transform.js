function transform(input) {
  var text = String(input || "");

  // Normalize line breaks and trim leading/trailing whitespace.
  var normalized = text.replace(/\r\n?/g, "\n").trim();
  if (!normalized) {
    return "";
  }

  // Remove empty lines and add numbering.
  var cleaned = normalized
    .split("\n")
    .map(function (line) { return line.trim(); })
    .filter(function (line) { return line.length > 0; })
    .map(function (line, index) { return (index + 1) + ". " + line; })
    .join("\n");

  // Demonstrate Deck built-in capability: extract URLs.
  var urls = Deck.detectURLs(normalized);
  if (urls && urls.trim().length > 0) {
    return cleaned + "\n\nExtracted URLs:\n" + urls;
  }

  return cleaned;
}
