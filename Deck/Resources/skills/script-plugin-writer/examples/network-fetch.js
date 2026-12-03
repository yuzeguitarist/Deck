/*
  Prerequisites:
  1) Set "permissions": { "network": true } in manifest.json
  2) The user explicitly authorizes network permission for this plugin in Deck
*/
function transform(input) {
  var targetURL = String(input || "").trim();
  if (!targetURL) {
    targetURL = "https://httpbin.org/get";
  }

  var response = fetch(targetURL, {
    method: "GET",
    headers: {
      "accept": "application/json"
    }
  });

  if (!response || response.error) {
    return "Request failed: " + ((response && response.error) || "Unknown error");
  }

  var bodyText = response.text() || "";
  if (bodyText.length > 800) {
    bodyText = bodyText.slice(0, 800) + "\n...[truncated]";
  }

  return "status: " + response.status + "\n" + bodyText;
}
