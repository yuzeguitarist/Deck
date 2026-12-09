# Security Policy | 安全政策

[跳转到中文](#中文版)

## Supported Versions

| Version | Supported |
| --- | --- |
| All versions | Yes |

## Reporting a Vulnerability

Use [GitHub's Report a vulnerability form](https://github.com/yuzeguitarist/Deck/security/advisories/new)
to submit a private report to the Deck maintainers. You can also find the form
under **Security → Advisories → Report a vulnerability**. If you cannot use
GitHub, email [security@deckclip.app](mailto:security@deckclip.app).

### Please do not

- Open a public GitHub issue for security reports.
- Disclose the issue publicly before a fix is released.
- Attempt to exploit the issue.

### Please do

- Identify the affected Deck version, component, and platform.
- Describe the issue, the steps needed to reproduce it, and its potential impact.
  Include a suggested fix if you have one.
- Remove personal data and secrets from any attachments.

### What to expect

1. **Acknowledgment**: We confirm receipt within 48 hours.
2. **Assessment**: We evaluate impact and severity.
3. **Fix**: We develop and test a patch.
4. **Release**: We ship a fixed version.
5. **Disclosure**: After release, we may publicly acknowledge the report and credit you (if you want).

### In Scope

- Deck macOS application and the DeckClip CLI and MCP server
- Deck-operated diagnostics and update services maintained in this repository
- Data handling and storage mechanisms

### Out of Scope

- Social engineering attacks
- Physical attacks
- Denial-of-service attacks
- Vulnerabilities in third-party dependencies (please report to the dependency maintainer)

## Files from other devices

Security mode encrypts the history database and the files in its `Blobs` folder. Files that come
from other devices are kept as they came, as files copied in Finder are: those of sync in the
`Received` folder of the storage folder, and those of LAN sharing in its `LANReceived` folder.
FileVault protects them on disk.

## Security Best Practices for Users

1. Download Deck only from official sources (GitHub Releases or our official website).
2. Verify SHA256 checksums before installation.
3. Keep Deck updated to the latest version.
4. Grant only the permissions Deck actually needs.

---

# 中文版

## 支持版本

| 版本 | 支持状态 |
| --- | --- |
| 所有版本 | 支持 |

## 报告漏洞

请使用 [GitHub 的 Report a vulnerability 表单](https://github.com/yuzeguitarist/Deck/security/advisories/new)
向 Deck 维护者私下报告漏洞。你也可从仓库的 **Security → Advisories → Report a vulnerability**
打开表单。如果无法使用 GitHub，请发送邮件至 [security@deckclip.app](mailto:security@deckclip.app)。

### 请勿

- 通过公开 GitHub Issue 提交安全漏洞
- 在修复发布前公开披露漏洞
- 主动利用漏洞进行测试或攻击

### 请这样做

- 说明受影响的 Deck 版本、组件和平台。
- 描述问题、复现条件和潜在影响。如已有修复建议，也可一并提交。
- 提交附件前请移除个人信息和密钥。

### 处理流程

1. **确认收件**：48 小时内确认收到报告
2. **风险评估**：评估影响范围和严重程度
3. **修复验证**：开发并测试修复方案
4. **发布修复**：发布包含修复的版本
5. **公开披露**：在修复发布后，酌情公开说明并感谢报告者（如其愿意）

### 适用范围

- Deck macOS 应用、DeckClip CLI 和 MCP 服务器
- 本仓库维护、由 Deck 运营的诊断和更新服务
- 数据处理和存储机制

### 不在范围

- 社会工程攻击
- 物理攻击
- 拒绝服务（DoS）攻击
- 第三方依赖项的漏洞（请直接联系对应维护者）

### 来自其他设备的文件

安全模式会加密历史数据库及其 `Blobs` 文件夹中的文件。来自其他设备的文件按原样保存，与在访达中拷贝的文件一样：同步收到的文件在存储文件夹的 `Received` 文件夹中，局域网共享收到的文件在其 `LANReceived` 文件夹中。它们在磁盘上由文件保险箱（FileVault）保护。

### 用户安全最佳实践

1. 仅从官方渠道（GitHub Releases 或官网）下载 Deck。
2. 安装前验证 SHA256 校验和。
3. 保持 Deck 为最新版本。
4. 只授予 Deck 所需的权限。

---

感谢你帮助我们一起保护 Deck 和用户的安全。
