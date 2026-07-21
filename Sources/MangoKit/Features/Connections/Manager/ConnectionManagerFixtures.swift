import Foundation

/// The verification fixture for design 2c: six connections across two groups, two of them
/// starred, one read-only production, exactly as the approved screen shows.
///
/// Used by the self-tests and the snapshot cases only — never by the running app, which reads
/// the user's real `ProfilesStore`. Every URI here is one of the live endpoints in ``DevServers``
/// (or the srv host the design itself spells), so a self-test can actually connect to what it
/// renders.
enum ConnectionManagerFixtures {

    /// The Atlas-style srv host from the design markup — used for the one profile that exercises
    /// `mongodb+srv` rendering.
    static let srvHost = "mongodb+srv://cluster0.hx2f1.mongodb.net"

    /// Builds the six profiles. `now` anchors the "last used" column so snapshots are stable.
    static func designSixProfiles(now: Date = Date()) -> [ConnectionProfile] {
        var profiles: [ConnectionProfile] = []

        profiles.append(
            make(
                name: "acme-staging",
                uri: DevServers.replicaSet,
                environment: .staging,
                color: .amber,
                group: "Acme",
                favorite: true,
                lastUsed: now.addingTimeInterval(-6 * 3600)
            )
        )

        var prod = make(
            name: "acme-prod",
            uri: DevServers.authRoot,
            environment: .prod,
            color: .terracotta,
            group: "Acme",
            favorite: true,
            lastUsed: now.addingTimeInterval(-2 * 86_400)
        )
        prod.isReadOnly = true
        profiles.append(prod)

        var dev = make(
            name: "acme-dev",
            uri: DevServers.standalone,
            environment: .dev,
            color: .sage,
            group: "Acme",
            favorite: false,
            lastUsed: now.addingTimeInterval(-6 * 3600 - 600)
        )
        dev.ssh.isEnabled = true
        dev.ssh.host = "bastion.acme.io"
        dev.ssh.user = "deploy"
        profiles.append(dev)

        profiles.append(
            make(
                name: "acme-analytics",
                uri: DevServers.standalone(database: DevServers.Seeded.analytics),
                environment: .staging,
                color: .lilac,
                group: "Acme",
                favorite: false,
                lastUsed: now.addingTimeInterval(-21 * 86_400)
            )
        )

        profiles.append(
            make(
                name: "local-dev",
                uri: DevServers.standalone,
                environment: .dev,
                color: .steel,
                group: "Personal",
                favorite: false,
                lastUsed: now.addingTimeInterval(-5 * 86_400)
            )
        )

        profiles.append(
            make(
                name: "side-project",
                uri: srvHost,
                environment: .dev,
                color: .neutral,
                group: "Personal",
                favorite: false,
                lastUsed: now.addingTimeInterval(-60 * 86_400)
            )
        )

        return profiles
    }

    // MARK: Helper

    private static func make(
        name: String,
        uri uriString: String,
        environment: ConnectionEnvironment,
        color: ConnectionColorTag,
        group: String,
        favorite: Bool,
        lastUsed: Date?
    ) -> ConnectionProfile {
        var profile: ConnectionProfile
        if let uri = MongoURI.parse(uriString) {
            profile = ConnectionProfile(name: name, uri: uri, environment: environment)
        } else {
            profile = ConnectionProfile(name: name, environment: environment, uriString: uriString)
        }
        profile.colorTag = color
        profile.group = group
        profile.isFavorite = favorite
        profile.lastUsedAt = lastUsed
        return profile
    }
}
