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
        self.log = open(self.storage / "app.log", "w+")
        self.app = subprocess.Popen(
            [Path(os.environ["DECK_APP"]) / "Contents/MacOS/Deck", "-AppleLanguages", "(en)"],
            env=environment, stdin=subprocess.PIPE, stdout=self.log, stderr=subprocess.STDOUT)
        self.files = self.home / "Library/Application Support/Deck"
        for _ in range(600):
            if "DECKCLIP_READY" in Path(self.log.name).read_text():
                return
            if self.app.poll() is not None:
                break
            time.sleep(0.1)
        raise RuntimeError("Deck did not start:\n" + Path(self.log.name).read_text()[-4000:])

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


class Clips(unittest.TestCase):
    def test_reading(self):
        self.assertIn("Connected to Deck", deckclip("health"))
        items = deckclip("list", "-n", "3", "--json")["items"]
        self.assertEqual(len(items), 3)
        older = deckclip("list", "-n", "1", "--before", items[0]["item_id"], "--json")["items"]
        self.assertEqual(older[0]["item_id"], items[1]["item_id"])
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
        self.assertIn("told to fail", failed["error"])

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

    def use(self, tool, *options, **arguments):
        """Has the AI call a tool, and returns what the tool gave it."""
        return json.loads(deckclip("-p", f"tool {tool} {json.dumps(arguments)}", *options))

    def test_every_tool_for_clips(self):
        found = self.use("search_clipboard", query="/app:Mail")["items"]
        self.assertEqual([it["app"] for it in found], ["Mail"])
        self.assertGreater(self.use("search_clipboard", limit=3)["count"], 2)
        self.assertIn("1,280.00", self.use("read_clipboard", item_ids=[1])["items"][0]["text"])
        saved = self.use("write_clipboard", text="from the AI", title="Written", tag="Made by AI")
        self.assertIn("Made by AI", self.use("list_tags")["tags"])
        tagged = self.use("search_clipboard", tag="Made by AI")["items"]
        self.assertEqual([(it["item_id"], it["title"], it["tag"]) for it in tagged], [(saved["item_id"], "Written", "Made by AI")])
        self.assertTrue(self.use("update_clipboard", item_ids=[saved["item_id"]], tag="important", title="Renamed")["ok"])
        self.assertEqual(deckclip("get", saved["item_id"], "--json")["custom_title"], "Renamed")
        statistics = self.use("clipboard_stats", days=2)
        self.assertGreater(statistics["items"], 5)
        self.assertIn("Notes", [it["name"] for it in statistics["by_app"]])
        self.assertEqual(self.use("transform_text", operation="uppercase", text="deck")["output"], "DECK")
        self.assertIn("uppercase", self.use("transform_text", operation="nothing", text="x")["error"])
        self.assertEqual(self.use("save_template", text="Kind regards", library="Mail")["library"], "Mail")
        self.assertEqual(self.use("list_templates", query="regards")["libraries"][0]["templates"], ["Kind regards"])
        self.assertTrue(self.use("delete_clipboard", item_ids=[saved["item_id"]])["denied"])
        self.assertEqual(self.use("delete_clipboard", "--yes", item_ids=[saved["item_id"]])["deleted"], 1)
        self.assertIn("no tool", self.use("nothing_like_this")["error"])

    def test_asking_before_every_change(self):
        self.assertTrue(self.use("write_clipboard", "--permissions", "ask", text="x")["denied"])
        self.assertTrue(self.use("search_clipboard", "--permissions", "ask", query="invoice")["ok"])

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

    def test_stopping(self):
        chat = deckclip("-b", "-p", "slowly please").strip()
        time.sleep(0.6)
        deckclip("-r", chat, "-p", "too early", code=1)
        deckclip("chats", "stop", chat)
        self.assertIn("word1", deckclip("chats", "wait", chat))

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
        chat.wait_for("Allow in this chat")
        chat.type("y")
        chat.wait_for("The tool said")
        deckclip("get", clip, code=1)
        chat.type("slowly\r")
        chat.wait_for("word9")
        chat.type("\x1b")
        chat.wait_for("Stopped")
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
