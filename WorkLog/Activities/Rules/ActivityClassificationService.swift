import Foundation

nonisolated enum ActivityClassificationService {
    typealias Classification = (category: ActivityCategory, rating: ActivityRating)

    /// Verificado antes de pedir metadados da janela ao macOS.
    static func ignoresApplication(_ context: ActivityContext, rules: [ActivityRule]) -> Bool {
        rules.contains { $0.rating == .ignored && $0.isApplicationOnly && $0.matches(context) }
    }

    static func classify(_ context: ActivityContext, rules: [ActivityRule]) -> Classification {
        var best: ActivityRule?
        for rule in rules where rule.matches(context) {
            if rule.rating == .ignored { return (rule.category, .ignored) }
            if rule.specificity >= (best?.specificity ?? 0) { best = rule }
        }
        if let best { return (best.category, best.rating) }

        if var host = context.domain.flatMap(ActivityDomain.normalized) {
            // Começa pelo host mais específico e só remove rótulos DNS inteiros.
            while !host.isEmpty {
                if let match = sites[host] { return match }
                guard let dot = host.firstIndex(of: ".") else { break }
                host.removeSubrange(...dot)
            }
        }
        return applications[context.bundleID.lowercased()]
            ?? applications[context.appName.lowercased()]
            ?? (.other, .unclassified)
    }

    private static let applications = catalog([
        (.development, .productive, [
            "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "Visual Studio Code", "VS Code", "Code",
            "com.apple.dt.Xcode", "Xcode", "com.apple.Terminal", "Terminal", "com.googlecode.iterm2", "iTerm2",
            "com.jetbrains.rider", "Rider", "com.jetbrains.intellij", "IntelliJ IDEA", "PyCharm", "WebStorm",
            "com.todesktop.230313mzl4w4u92", "Cursor", "Windsurf", "Zed", "Warp", "Ghostty", "Android Studio"
        ]),
        (.database, .productive, ["org.jkiss.dbeaver.core.product", "DBeaver", "DataGrip", "com.jetbrains.datagrip", "TablePlus", "pgAdmin 4"]),
        (.ai, .productive, ["com.openai.codex", "Codex", "com.openai.chat", "ChatGPT", "com.anthropic.claudefordesktop", "Claude"]),
        (.communication, .productive, ["com.microsoft.teams", "com.microsoft.teams2", "Microsoft Teams", "Teams", "com.tinyspeck.slackmacgap", "Slack", "us.zoom.xos", "zoom.us", "Zoom Workplace"]),
        (.communication, .neutral, ["net.whatsapp.WhatsApp", "WhatsApp", "Telegram", "Discord", "com.apple.MobileSMS", "Mensagens"]),
        (.management, .productive, ["Jira", "Trello", "Linear", "Asana", "ClickUp"]),
        (.documentation, .productive, ["md.obsidian", "Obsidian", "notion.id", "Notion", "com.microsoft.Word", "Microsoft Word", "Pages", "Notes", "Notas"]),
        (.design, .productive, ["com.figma.Desktop", "Figma", "com.adobe.Photoshop", "Adobe Photoshop", "Sketch", "Illustrator"]),
        (.browsing, .neutral, ["com.google.Chrome", "Google Chrome", "com.apple.Safari", "Safari", "org.mozilla.firefox", "Firefox", "Arc", "Brave Browser", "Microsoft Edge", "Opera"]),
        (.media, .neutral, ["YouTube", "com.spotify.client", "Spotify", "com.apple.Music", "VLC", "QuickTime Player"]),
        (.entertainment, .unproductive, ["Netflix", "Disney+", "Prime Video", "Steam"]),
        (.social, .unproductive, ["Instagram", "Facebook", "TikTok"]),
        (.system, .neutral, ["com.apple.finder", "Finder", "com.apple.systempreferences", "System Settings", "Ajustes do Sistema", "Activity Monitor"])
    ])

    private static let sites = catalog([
        (.development, .productive, ["github.com", "gitlab.com", "bitbucket.org", "stackoverflow.com", "developer.apple.com"]),
        (.ai, .productive, ["chatgpt.com", "chat.openai.com", "claude.ai", "gemini.google.com"]),
        (.communication, .productive, ["slack.com", "teams.microsoft.com", "meet.google.com", "zoom.us"]),
        (.communication, .neutral, ["whatsapp.com", "telegram.org", "discord.com"]),
        (.management, .productive, ["atlassian.net", "trello.com", "linear.app", "asana.com"]),
        (.documentation, .productive, ["notion.so", "docs.google.com"]),
        (.design, .productive, ["figma.com"]),
        (.media, .neutral, ["youtube.com", "youtu.be", "spotify.com"]),
        (.entertainment, .unproductive, ["netflix.com", "primevideo.com", "disneyplus.com"]),
        (.social, .unproductive, ["instagram.com", "facebook.com", "tiktok.com", "x.com", "twitter.com"])
    ])

    private static func catalog(_ groups: [(ActivityCategory, ActivityRating, [String])]) -> [String: Classification] {
        var entries: [String: Classification] = [:]
        for (category, rating, keys) in groups {
            for key in keys { entries[key.lowercased()] = (category, rating) }
        }
        return entries
    }
}
