import Foundation
import Testing

/// Language badge and syntax highlighting depend on `detectCodeLanguage`.
@Suite("Code language detection")
struct LanguageDetectionTests {
    private let service = SmartTextService.shared

    nonisolated private static let swiftSnippet = """
    import Foundation
    import SwiftUI

    struct ContentView: View {
        @State private var count = 0

        var body: some View {
            Button("Tap") {
                count += 1
            }
        }
    }
    """

    nonisolated private static let pythonSnippet = """
    def calculate_sum(numbers):
        total = 0
        for num in numbers:
            total += num
        return total

    if __name__ == "__main__":
        print(calculate_sum([1, 2, 3]))
    """

    nonisolated private static let javascriptSnippet = """
    const express = require('express');
    const app = express();

    app.get('/', (req, res) => {
        res.send('Hello World');
    });

    app.listen(3000);
    """

    nonisolated private static let typescriptSnippet = """
    interface User {
        name: string;
        age: number;
        email?: string;
    }

    function greet(user: User): void {
        console.log(`Hello, ${user.name}`);
    }
    """

    nonisolated private static let goSnippet = """
    package main

    import "fmt"

    func main() {
        result := add(5, 3)
        if err != nil {
            fmt.Println("Error:", err)
        }
    }
    """

    nonisolated private static let rustSnippet = """
    fn main() {
        let mut counter = 0;
        let result = match counter {
            0 => "zero",
            _ => "other",
        };
        println!("{}", result);
    }
    """

    nonisolated private static let javaSnippet = """
    public class HelloWorld {
        public static void main(String[] args) {
            System.out.println("Hello, World!");
        }
    }
    """

    nonisolated private static let sqlSnippet = """
    SELECT u.name, COUNT(o.id) as order_count
    FROM users u
    LEFT JOIN orders o ON u.id = o.user_id
    WHERE u.created_at > '2024-01-01'
    GROUP BY u.name
    ORDER BY order_count DESC;
    """

    nonisolated private static let jsonSnippet = """
    {
        "name": "John Doe",
        "age": 30,
        "email": "john@example.com",
        "hobbies": ["reading", "coding"],
        "active": true
    }
    """

    nonisolated private static let yamlSnippet = """
    ---
    name: test
    items:
      - a
      - b
    """

    nonisolated private static let xmlSnippet = """
    <?xml version="1.0" encoding="UTF-8"?>
    <note>
      <to>Tove</to>
    </note>
    """

    nonisolated private static let htmlSnippet = """
    <!DOCTYPE html>
    <html>
    <head>
        <title>Test Page</title>
    </head>
    <body>
        <div class="container">
            <h1>Welcome</h1>
            <p>This is a test.</p>
        </div>
    </body>
    </html>
    """

    nonisolated private static let cssSnippet = """
    .container {
        display: flex;
        justify-content: center;
        background-color: #f0f0f0;
        padding: 20px;
        border-radius: 8px;
    }

    @media (max-width: 768px) {
        .container {
            flex-direction: column;
        }
    }
    """

    nonisolated private static let samples: [(String, SmartTextService.CodeLanguage)] = [
        (swiftSnippet, .swift),
        (pythonSnippet, .python),
        (javascriptSnippet, .javascript),
        (typescriptSnippet, .typescript),
        (goSnippet, .go),
        (rustSnippet, .rust),
        (javaSnippet, .java),
        (sqlSnippet, .sql),
        (jsonSnippet, .json),
        (yamlSnippet, .yaml),
        (xmlSnippet, .xml),
        (htmlSnippet, .html),
        (cssSnippet, .css),
    ]

    @Test("A realistic snippet is detected as its own language", arguments: samples)
    func detectsLanguage(code: String, expected: SmartTextService.CodeLanguage) {
        #expect(service.detectCodeLanguage(in: code) == expected)
    }

    @Test("An empty JSON object is still detected as JSON")
    func emptyJSONObject() {
        #expect(service.detectCodeLanguage(in: "{}") == .json)
    }

    @Test("Prose, log output and short text are not labelled as code", arguments: [
        "这是一段普通的中文文本。\n它包含多行内容，但不是代码。\n我们在这里讨论一些日常话题。",
        """
        2024-12-03 13:25:30.123 [INFO] Application started
        2024-12-03 13:25:31.456 [DEBUG] Loading configuration
        2024-12-03 13:25:32.789 [WARN] Cache miss for key: user_123
        2024-12-03 13:25:33.012 [ERROR] Failed to connect to database
        """,
        "Hello World",
    ])
    func nonCodeHasNoLanguage(text: String) {
        #expect(service.detectCodeLanguage(in: text) == nil)
    }

    @Test("Swift source is reported through analyze() and carries no contact entities")
    func analyzeReportsCodeLanguage() {
        let result = service.analyze("""
        func hello() {
            print("Hello, World!")
        }
        """)
        #expect(result.codeLanguage == .swift)
        #expect(result.emails.isEmpty)
        #expect(result.phones.isEmpty)
    }
}
