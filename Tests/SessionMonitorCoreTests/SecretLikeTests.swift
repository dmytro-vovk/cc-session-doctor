import Testing
@testable import SessionMonitorCore

/// The secret-like ignored-file check (NOTES.md: vendored trees blocked 6 of 51 real worktrees).
@Suite struct SecretLikeTests {
    /// Outside vendored or build trees any part of the path still counts, folders included.
    @Test func projectFilesStillMatchAnywhereInThePath() {
        for p in [".env", ".env.local", "config/.env", "config/secrets/prod.yml", "deploy/server.pem",
                  "tls/server.key", "aws/credentials", "keys/id_rsa", "keys/id_ed25519.pub", "my_secret.txt"] {
            #expect(WorktreeInspector.isSecretLike(p), "\(p)")
        }
        #expect(!WorktreeInspector.isSecretLike("build/app.o"))
        #expect(!WorktreeInspector.isSecretLike("logs/run.log"))
    }

    /// Inside vendored or build trees only `.env` files count: their test keys, source files named
    /// "secret" and icons like user-secret.svg are not the worktree's own secrets.
    @Test func vendoredTreesCountOnlyEnvFiles() {
        for p in ["macos/PacketTunnel/.wgkit-out/tmp/b/goroot/src/crypto/tls/testdata/example-cert.pem",
                  "x/goroot/src/crypto/x509/platform_root_key.pem",
                  "x/goroot/src/runtime/secret/doc.go",
                  "node_modules/@fortawesome/fontawesome-free/svgs/solid/user-secret.svg",
                  "web/node_modules/pkg/test/fixtures/server.key",
                  "macos/PacketTunnel/.build/out/v5/records/2S/NSURLCredentialStorage.h-1J3WNAIJ72L2S",
                  "vendor/github.com/x/y/testdata/id_rsa",
                  "pkg/testdata/client.pem",
                  "dist/credentials.js"] {
            #expect(!WorktreeInspector.isSecretLike(p), "\(p)")
        }
        for p in ["node_modules/some-pkg/.env", "web/node_modules/pkg/.env.production", "vendor/x/.env",
                  ".build/.env", "dist/.env.local"] {
            #expect(WorktreeInspector.isSecretLike(p), "\(p)")
        }
    }

    /// A direnv `.envrc` shipped inside a package (summernote has one) is the package's, not a secret
    /// of this worktree; `.env` with a separator after it still is. Outside vendored trees `.envrc` counts.
    @Test func vendoredEnvrcDoesNotCountButEnvVariantsDo() {
        #expect(!WorktreeInspector.isSecretLike("node_modules/summernote/.envrc"))
        #expect(!WorktreeInspector.isSecretLike("vendor/x/.envs/readme"))
        for p in ["node_modules/x/.ENV", "node_modules/x/.env-prod", "node_modules/x/.env_local", "dist/.env.local"] {
            #expect(WorktreeInspector.isSecretLike(p), "\(p)")
        }
        #expect(WorktreeInspector.isSecretLike(".envrc"))
        #expect(WorktreeInspector.isSecretLike("tools/.envrc"))
    }

    /// A folder whose name only contains a vendored name is not a vendored tree.
    @Test func onlyWholeFolderNamesMarkAVendoredTree() {
        #expect(WorktreeInspector.isSecretLike("my_node_modules_backup/server.pem"))
        #expect(WorktreeInspector.isSecretLike("distribution/server.key"))
        #expect(WorktreeInspector.isSecretLike("vendor.pem")) // a file named like a folder is still a file
    }
}
