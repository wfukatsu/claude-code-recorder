import Foundation

/// Identity payload passed to the Java engine via `CCREC_IDENTITY_JSON` and stored in spool entries.
public struct ResolvedIdentity: Codable, Equatable, Sendable {
    public struct AccountPayload: Codable, Equatable, Sendable {
        public let accountId: String
        public let email: String
        public let displayName: String
        public let orgId: String
        public let orgName: String
        public let authMethod: String

        enum CodingKeys: String, CodingKey {
            case accountId = "account_id"
            case email
            case displayName = "display_name"
            case orgId = "org_id"
            case orgName = "org_name"
            case authMethod = "auth_method"
        }

        public init(
            accountId: String,
            email: String = "",
            displayName: String = "",
            orgId: String = "",
            orgName: String = "",
            authMethod: String
        ) {
            self.accountId = accountId
            self.email = email
            self.displayName = displayName
            self.orgId = orgId
            self.orgName = orgName
            self.authMethod = authMethod
        }
    }

    public let hostId: String
    public let account: AccountPayload

    enum CodingKeys: String, CodingKey {
        case hostId = "host_id"
        case account
    }

    public init(hostId: String, account: AccountPayload) {
        self.hostId = hostId
        self.account = account
    }

    public func jsonString(pretty: Bool = false) -> String {
        let encoder = JSONEncoder()
        if pretty {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

public enum IdentityResolver {
    private struct ClaudeConfig: Decodable {
        struct OAuthAccount: Decodable {
            let accountUuid: String?
            let emailAddress: String?
            let displayName: String?
            let fullName: String?
            let organizationUuid: String?
            let organizationName: String?
        }
        let oauthAccount: OAuthAccount?
    }

    /// Resolves who is using Claude Code right now:
    /// 1. `CCREC_ACCOUNT_ID` environment variable (administrator override)
    /// 2. Logged-in Claude Code OAuth account from `.claude.json`
    /// 3. Local OS username (`local-<user>`)
    public static func resolve(
        paths: CCRecPaths = CCRecPaths(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ResolvedIdentity {
        let hostId = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let effectiveHost = hostId.isEmpty ? "unknown-host" : hostId

        if let adminId = environment["CCREC_ACCOUNT_ID"], !adminId.isEmpty {
            return ResolvedIdentity(
                hostId: effectiveHost,
                account: .init(
                    accountId: adminId,
                    email: environment["CCREC_ACCOUNT_EMAIL"] ?? "",
                    displayName: environment["CCREC_ACCOUNT_NAME"] ?? "",
                    orgId: environment["CCREC_ORG_ID"] ?? "",
                    orgName: environment["CCREC_ORG_NAME"] ?? "",
                    authMethod: "env"
                )
            )
        }

        if let data = try? Data(contentsOf: paths.claudeConfigFile),
           let config = try? JSONDecoder().decode(ClaudeConfig.self, from: data),
           let oauth = config.oauthAccount,
           let uuid = oauth.accountUuid,
           !uuid.isEmpty
        {
            return ResolvedIdentity(
                hostId: effectiveHost,
                account: .init(
                    accountId: uuid,
                    email: oauth.emailAddress ?? "",
                    displayName: oauth.displayName ?? oauth.fullName ?? "",
                    orgId: oauth.organizationUuid ?? "",
                    orgName: oauth.organizationName ?? "",
                    authMethod: "oauth"
                )
            )
        }

        let username = NSUserName()
        return ResolvedIdentity(
            hostId: effectiveHost,
            account: .init(
                accountId: "local-\(username)",
                email: "",
                displayName: username,
                orgId: "",
                orgName: "",
                authMethod: "local"
            )
        )
    }
}
