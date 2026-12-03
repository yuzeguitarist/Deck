import Foundation
import Testing

/// Entity chips shown on a text card: emails, links, phones, IPs, tags, mentions.
@Suite("Text entity detection")
struct TextEntityDetectionTests {
    private let service = SmartTextService.shared

    // MARK: Email

    @Test("Emails are extracted from surrounding text", arguments: [
        ("Please contact me at john.doe@example.com for more info.", ["john.doe@example.com"]),
        ("Contact: admin@site.com or support@company.org", ["admin@site.com", "support@company.org"]),
        ("Send to user+newsletter@example.com", ["user+newsletter@example.com"]),
        ("mailto:alice%2Btag@example.com,bob@example.org?subject=Hi", ["alice+tag@example.com", "bob@example.org"]),
    ])
    func extractsEmails(text: String, expected: [String]) {
        #expect(Set(service.detectEmails(in: text)) == Set(expected))
        #expect(service.detectEmails(in: text).count == expected.count)
    }

    @Test("Incomplete addresses and @2x asset names are not emails", arguments: [
        "This is not an email: @example.com or user@",
        "icon@2x.png",
    ])
    func rejectsNonEmails(text: String) {
        #expect(service.detectEmails(in: text).isEmpty)
    }

    // MARK: URL

    @Test("A single URL is found with the expected host", arguments: [
        ("Visit http://example.com for details", "example.com"),
        ("Secure site: https://secure.example.com/path?query=value", "secure.example.com"),
        ("Visit apple.com for more info", "apple.com"),
        ("See https://example.com).", "example.com"),
        ("Go to localhost:8080/test", "localhost"),
        ("Router: http://192.168.0.1:8080", "192.168.0.1"),
    ])
    func detectsURLHost(text: String, host: String) {
        let urls = service.detectURLs(in: text)
        #expect(urls.count == 1)
        #expect(urls.first?.host == host)
    }

    @Test("Multiple URLs in one text are all returned")
    func detectsMultipleURLs() {
        let urls = service.detectURLs(in: "Check https://site1.com and http://site2.org")
        #expect(urls.map(\.host) == ["site1.com", "site2.org"])
    }

    @Test("Balanced parentheses in a URL path are preserved")
    func keepsBalancedParentheses() {
        let urls = service.detectURLs(in: "Wikipedia: https://en.wikipedia.org/wiki/Function_(mathematics)")
        #expect(urls.count == 1)
        #expect(urls.first?.absoluteString.contains("Function_(mathematics)") == true)
    }

    @Test("Source file names are not treated as links")
    func filenameIsNotURL() {
        #expect(service.detectURLs(in: "open main.swift").isEmpty)
    }

    @Test("isURL accepts a URL and rejects plain text")
    func isURLClassification() {
        #expect(service.isURL("https://example.com/path"))
        #expect(!service.isURL("Just plain text"))
    }

    // MARK: Phone

    @Test("Phone numbers in common formats are found", arguments: [
        "我的电话是 13812345678",
        "Call me at +86 13912345678",
        "Contact: +1 (555) 123-4567",
        "Call +44 20 7946 0958",
    ])
    func detectsPhone(text: String) {
        #expect(service.detectPhoneNumbers(in: text).count == 1)
    }

    @Test("A Chinese mobile number is returned with its digits intact")
    func phoneKeepsDigits() {
        let phones = service.detectPhoneNumbers(in: "我的电话是 13812345678")
        #expect(phones.first?.contains("13812345678") == true)
    }

    @Test("Repeated digits and numbers inside code are not phones", arguments: [
        "order: 0000000000",
        "let value = 13812345678",
    ])
    func rejectsNonPhones(text: String) {
        #expect(service.detectPhoneNumbers(in: text).isEmpty)
    }

    // MARK: IP

    @Test("IPv4 addresses are extracted", arguments: [
        ("Server IP: 192.168.1.100", ["192.168.1.100"]),
        ("Primary: 10.0.0.1, Secondary: 10.0.0.2", ["10.0.0.1", "10.0.0.2"]),
        ("Max IP: 255.255.255.255", ["255.255.255.255"]),
        ("Invalid: 256.300.400.500", []),
    ])
    func extractsIPs(text: String, expected: [String]) {
        #expect(service.detectIPAddresses(in: text) == expected)
    }

    // MARK: Hashtags and mentions

    @Test("Hashtags in Latin and CJK scripts are extracted", arguments: [
        ("Love this #SwiftUI framework!", ["#SwiftUI"]),
        ("今天天气真好 #美好生活", ["#美好生活"]),
        ("#iOS #macOS #SwiftUI development", ["#iOS", "#macOS", "#SwiftUI"]),
    ])
    func extractsHashtags(text: String, expected: [String]) {
        #expect(service.detectHashtags(in: text) == expected)
    }

    @Test("Mentions are extracted", arguments: [
        ("Thanks @john_doe for the help!", ["@john_doe"]),
        ("cc @alice @bob @charlie", ["@alice", "@bob", "@charlie"]),
    ])
    func extractsMentions(text: String, expected: [String]) {
        #expect(service.detectMentions(in: text) == expected)
    }

    @Test("The domain part of an email is not a mention")
    func emailIsNotMention() {
        #expect(service.detectMentions(in: "contact me at john@example.com").isEmpty)
    }

    // MARK: Combined analysis

    @Test("analyze() finds every entity kind in a mixed text")
    func analyzeMixedText() {
        let result = service.analyze("""
        联系我：john@example.com
        网站：https://mysite.com
        电话：13812345678
        服务器 IP：192.168.1.1
        标签：#coding
        提及：@johndoe
        """)
        #expect(result.emails == ["john@example.com"])
        #expect(result.urls.map(\.host) == ["mysite.com"])
        #expect(result.phones.count == 1)
        #expect(result.ipAddresses == ["192.168.1.1"])
        #expect(result.hashtags == ["#coding"])
        #expect(result.mentions == ["@johndoe"])
    }
}
