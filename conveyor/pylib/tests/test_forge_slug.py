# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/forge/slug.py
"""Unit tests for conveyor/pylib/forge/slug.py.

Run by conveyor/unit/unit.sh when pylib/forge/slug.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_forge_slug.
"""
import unittest

from pylib.forge import slug


class ParseRemoteTests(unittest.TestCase):
    def test_github_and_ghes_remotes(self):
        # Bug caught: GitHub/GHES HTTPS or SSH remotes losing host/org/repo coordinates or default port stripping.
        cases = (
            ("https://GitHub.com:443/Acme/Alpha.git", "github.com", "acme/alpha"),
            ("git@github.com:Acme/Alpha.git", "github.com", "acme/alpha"),
            ("ssh://git@github.com:22/Acme/Alpha", "github.com", "acme/alpha"),
            ("https://github.example.com/Acme/Beta.git", "github.example.com", "acme/beta"),
            ("git@ghe.example.com:Acme/Beta.git", "ghe.example.com", "acme/beta"),
        )
        for url, host, repo in cases:
            with self.subTest(url=url):
                parsed = slug.parse_remote(url)
                self.assertIsNotNone(parsed)
                assert parsed is not None
                self.assertEqual(parsed.provider, "github")
                self.assertEqual(parsed.host, host)
                self.assertEqual(parsed.repo, repo)
                self.assertEqual(parsed.slug, repo)
                self.assertEqual(
                    parsed.suggested_tracker(),
                    {"type": "github", "host": host, "repo": repo, "forge": "same"},
                )
                self.assertEqual(parsed.confidence, "high")

    def test_gitlab_flat_and_nested_subgroups(self):
        # Bug caught: GitLab nested subgroup paths truncated to two segments or misclassified on self-hosted hosts.
        cases = (
            ("https://gitlab.com/group/repo.git", "gitlab.com", "group", "group/repo"),
            ("git@gitlab.com:group/sub/repo.git", "gitlab.com", "group", "group/sub/repo"),
            ("ssh://git@gitlab.example.com/group/sub/deep/repo.git", "gitlab.example.com", "group", "group/sub/deep/repo"),
            ("https://gitlab.example.com/group/sub/repo", "gitlab.example.com", "group", "group/sub/repo"),
        )
        for url, host, org, repo in cases:
            with self.subTest(url=url):
                parsed = slug.parse_remote(url)
                self.assertIsNotNone(parsed)
                assert parsed is not None
                self.assertEqual(parsed.provider, "gitlab")
                self.assertEqual(parsed.host, host)
                self.assertEqual(parsed.org, org)
                self.assertEqual(parsed.repo, repo)
                self.assertEqual(parsed.slug, repo)
                self.assertEqual(
                    parsed.suggested_tracker(),
                    {"type": "gitlab", "host": host, "repo": repo, "forge": "same"},
                )

    def test_azure_repos_https_and_ssh(self):
        # Bug caught: Azure Repos HTTPS (_git) or SSH (v3/) URLs failing to extract org, project, and repo separately or rejecting %20 spaces.
        cases = (
            ("https://dev.azure.com/Acme/MyProj/_git/App", "myproj", "app"),
            ("https://Acme" + "@dev.azure.com/Acme/MyProj/_git/App", "myproj", "app"),
            ("https://dev.azure.com:443/Acme/MyProj/_git/App.git", "myproj", "app"),
            ("git@ssh.dev.azure.com:v3/Acme/MyProj/App", "myproj", "app"),
            ("ssh://git@ssh.dev.azure.com:22/v3/Acme/MyProj/App.git", "myproj", "app"),
            ("https://dev.azure.com/Acme/My%20Project/_git/App", "my project", "app"),
            ("https://dev.azure.com/Acme/My%20Project/_git/My%20App.git", "my project", "my app"),
            ("git@ssh.dev.azure.com:v3/Acme/My%20Project/App", "my project", "app"),
            ("ssh://git@ssh.dev.azure.com:22/v3/Acme/My%20Project/My%20App.git", "my project", "my app"),
        )
        for url, project, repo in cases:
            with self.subTest(url=url):
                parsed = slug.parse_remote(url)
                self.assertIsNotNone(parsed)
                assert parsed is not None
                self.assertEqual(parsed.provider, "azure-devops")
                self.assertEqual(parsed.host, "dev.azure.com")
                self.assertEqual(parsed.org, "acme")
                self.assertEqual(parsed.project, project)
                self.assertEqual(parsed.repo, repo)
                self.assertEqual(parsed.slug, f"acme/{project}/{repo}")
                self.assertEqual(
                    parsed.suggested_tracker(),
                    {
                        "type": "azure-devops",
                        "host": "dev.azure.com",
                        "org": "acme",
                        "project": project,
                        "repo": repo,
                        "forge": "same",
                    },
                )

    def test_bare_ssh_and_unknown_host(self):
        # Bug caught: bare/absolute-path SSH remotes misclassified as GitLab/rejected, two-segment unknown hosts
        # mislabeled high confidence, or nested paths on unknown hosts suggested as GitHub or high-confidence GitLab.
        for url, host, repo in (
            ("git@box.example.com:project.git", "box.example.com", "project"),
            ("git@box.example.com:project", "box.example.com", "project"),
            ("ssh://git@box.example.com:2222/project.git", "box.example.com:2222", "project"),
            ("git+ssh://git@box.example.com/project", "box.example.com", "project"),
            ("git@box.example.com:/srv/git/project.git", "box.example.com", "srv/git/project"),
            ("ssh://git@box.example.com//srv/git/project.git", "box.example.com", "srv/git/project"),
            ("git@box.example.com:/opt/project.git", "box.example.com", "opt/project"),
        ):
            with self.subTest(url=url):
                parsed = slug.parse_remote(url)
                self.assertIsNotNone(parsed)
                assert parsed is not None
                self.assertEqual(parsed.provider, "ssh")
                self.assertEqual(parsed.host, host)
                self.assertEqual(parsed.repo, repo)
                self.assertEqual(parsed.slug, repo)
                self.assertEqual(parsed.suggested_tracker(), {"type": "local", "forge": "none"})
                self.assertEqual(parsed.suggested_forge()["provider"], "none")

        unknown = slug.parse_remote("git@code.example.com:org/repo.git")
        self.assertIsNotNone(unknown)
        assert unknown is not None
        self.assertEqual(unknown.provider, "unknown")
        self.assertEqual(unknown.confidence, "low")
        self.assertEqual(
            unknown.suggested_tracker(),
            {"type": "github", "host": "code.example.com", "repo": "org/repo", "forge": "auto"},
        )

        for url, host, org, repo in (
            ("https://bitbucket.example.com/scm/proj/repo.git", "bitbucket.example.com", "scm", "scm/proj/repo"),
            ("https://git.example.com/group/sub/repo", "git.example.com", "group", "group/sub/repo"),
            ("git@box.example.com:srv/git/project.git", "box.example.com", "srv", "srv/git/project"),
        ):
            with self.subTest(url=url):
                nested = slug.parse_remote(url)
                self.assertIsNotNone(nested)
                assert nested is not None
                self.assertEqual(nested.provider, "gitlab")
                self.assertEqual(nested.confidence, "low")
                self.assertEqual(nested.org, org)
                self.assertEqual(
                    nested.suggested_tracker(),
                    {"type": "gitlab", "host": host, "repo": repo, "forge": "auto"},
                )

    def test_rejects_malformed_and_disallowed_remotes(self):
        # Bug caught: invalid vendor shapes, nested GitHub paths, single-segment HTTP URLs, or local paths accepted.
        bad_urls = (
            "",
            "   ",
            "/abs/repo",
            "./rel/repo",
            "~/repo",
            "file:///tmp/repo",
            "https://example.com/only-one.git",
            "https://example.com/org/repo?x=1",
            "https://example.com/org/repo#frag",
            "https://example.com/org/../repo",
            "https://github.com/org/sub/repo.git",
            "https://dev.azure.com/org/proj/repo",
            "https://dev.azure.com/org/proj/_git/a/b",
            "git@ssh.dev.azure.com:org/proj/repo",
            "git@ssh.dev.azure.com:v2/org/proj/repo",
            "https://dev.azure.com/Acme/My%2FProject/_git/App",
            "https://dev.azure.com/Acme/%20Project/_git/App",
            "https://dev.azure.com/Acme/Project%20/_git/App",
            "https://dev.azure.com/Acme/My%20%20Project/_git/App",
            "https://dev.azure.com/Acme%20Org/Proj/_git/App",
            "git@ssh.dev.azure.com:v3/Acme/My%2FProj/App",
            "git@box.example.com:/srv/git/../project.git",
            "git@github.com:repo.git",
            "git@gitlab.com:repo.git",
            "git@dev.azure.com:repo.git",
            "ssh://git@ssh.dev.azure.com/repo.git",
            "git@example.com:repo\nb",
        )
        for bad in bad_urls:
            with self.subTest(bad=bad):
                self.assertIsNone(slug.parse_remote(bad))

    def test_redact_remote_url_strips_http_userinfo(self):
        # Bug caught: embedded HTTP/HTTPS credentials echoed in detect --json output.
        self.assertEqual(
            slug.redact_remote_url("https://oauth2:glpat-secret@gitlab.example.com:8443/grp/repo.git"),
            "https://gitlab.example.com:8443/grp/repo.git",
        )
        self.assertEqual(
            slug.redact_remote_url("https://acme" + "@dev.azure.com/acme/proj/_git/app"),
            "https://dev.azure.com/acme/proj/_git/app",
        )
        self.assertEqual(
            slug.redact_remote_url("git@github.com:acme/alpha.git"),
            "git@github.com:acme/alpha.git",
        )
        self.assertEqual(
            slug.redact_remote_url("ssh://deploy:ssh-secret@gitlab.example.com:2222/grp/repo.git"),
            "ssh://deploy@gitlab.example.com:2222/grp/repo.git",
        )
        self.assertEqual(
            slug.redact_remote_url("ssh://git@github.com/acme/alpha.git"),
            "ssh://git@github.com/acme/alpha.git",
        )
        # Bug caught: token-only origin URLs from git stderr or malformed IPv6 URLs with credentials failing or leaking.
        self.assertEqual(
            slug.redact_remote_url("https://ghp_secret@github.example.com"),
            "https://github.example.com",
        )
        self.assertEqual(
            slug.redact_remote_url("https://user:s3cret@[::1/acme/app.git"),
            "https://[::1/acme/app.git",
        )


if __name__ == "__main__":
    unittest.main()
