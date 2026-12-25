"""Safety properties of the production deployment files in deploy/.

They are static checks, so a later edit cannot quietly publish the database, bring back a source mount,
trust a client-supplied address, or run migrations as a side effect of starting containers.
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest
import yaml

from app.core.config import Settings

DEPLOY = Path(__file__).resolve().parents[3] / "deploy"
SCRIPTS = sorted((DEPLOY / "scripts").glob("*.sh"))
LONG_RUNNING = {"api", "db", "redis", "nginx"}
SECRETS = {"POSTGRES_PASSWORD", "REDIS_PASSWORD", "JWT_SECRET_KEY", "FIELD_ENCRYPTION_KEY"}


def _read(relative: str) -> str:
    return (DEPLOY / relative).read_text(encoding="utf-8")


def _directives(relative: str) -> str:
    """File content without comment lines."""
    return "\n".join(line for line in _read(relative).splitlines() if not line.lstrip().startswith("#"))


@pytest.fixture(scope="module")
def compose() -> dict:
    return yaml.safe_load(_read("docker-compose.prod.yml"))


@pytest.fixture(scope="module")
def template() -> dict[str, str]:
    pairs = (line.split("=", 1) for line in _read(".env.example").splitlines() if re.match(r"[A-Z_]+=", line))
    return {key: value.split(" #")[0].strip() for key, value in pairs}


class TestCompose:
    def test_only_nginx_publishes_ports_and_loopback_is_the_default(self, compose) -> None:
        services = compose["services"]
        assert {name for name, service in services.items() if "ports" in service} == {"nginx"}
        assert all("_BIND:-127.0.0.1}" in port for port in services["nginx"]["ports"])

    def test_database_and_redis_are_only_on_the_internal_network(self, compose) -> None:
        assert compose["networks"]["data"]["internal"] is True
        assert compose["services"]["db"]["networks"] == ["data"]
        assert compose["services"]["redis"]["networks"] == ["data"]
        assert compose["services"]["nginx"]["networks"] == ["edge"]

    def test_long_running_services_have_restart_health_log_and_memory_limits(self, compose) -> None:
        for name in LONG_RUNNING:
            service = compose["services"][name]
            assert service["restart"] == "unless-stopped", name
            assert service["healthcheck"]["test"], name
            assert service["logging"]["options"]["max-size"], name
            assert service["mem_limit"], name

    def test_the_app_has_no_reload_or_source_mount_and_is_locked_down(self, compose) -> None:
        for name in ("api", "migrate"):
            service = compose["services"][name]
            assert "--reload" not in str(service["command"])
            assert [volume["target"] for volume in service["volumes"]] == ["/run/secrets/firebase.json"]
            assert service["read_only"] is True
            assert service["cap_drop"] == ["ALL"]
            assert "user" not in service  # the image's non-root user must not be overridden

    def test_the_api_refuses_the_development_environment(self, compose) -> None:
        command = compose["services"]["api"]["command"][-1]
        assert "staging|production) ;;" in command
        assert command.index("exit 78") < command.index("exec uvicorn")

    def test_migrations_never_run_as_part_of_up(self, compose) -> None:
        assert compose["services"]["migrate"]["profiles"] == ["tools"]
        assert all("migrate" not in str(compose["services"][name].get("command", "")) for name in LONG_RUNNING)

    def test_postgres_data_is_persistent_and_no_password_is_hardcoded(self, compose) -> None:
        assert compose["services"]["db"]["volumes"] == ["postgres_data:/var/lib/postgresql/data"]
        assert "postgres_data" in compose["volumes"]
        text = _read("docker-compose.prod.yml")
        assert "devpassword" not in text
        for name in ("POSTGRES_PASSWORD", "REDIS_PASSWORD"):
            assert re.findall(rf"\$\{{{name}[^}}]*\}}", text)
            assert set(re.findall(rf"\$\{{{name}([^}}]*)\}}", text)) == {":?required"}


class TestEnvironmentTemplate:
    def test_secrets_are_blank(self, template) -> None:
        assert {name: template[name] for name in SECRETS} == dict.fromkeys(SECRETS, "")

    def test_every_required_application_setting_is_provided(self, compose, template) -> None:
        required = {name for name, field in Settings.model_fields.items() if field.is_required()}
        assert required <= set(template) | set(compose["services"]["api"]["environment"])


class TestNginx:
    def test_the_client_address_is_overwritten_to_match_one_trusted_hop(self, compose) -> None:
        proxy = _directives("nginx/snippets/proxy.conf")
        assert "proxy_set_header X-Forwarded-For $remote_addr;" in proxy
        assert "proxy_add_x_forwarded_for" not in proxy
        assert compose["services"]["api"]["environment"]["TRUSTED_PROXY_HOPS"] == "1"

    def test_hsts_is_sent_only_by_the_https_mode(self) -> None:
        senders = [
            path.name for path in (DEPLOY / "nginx").rglob("*.*") if "Strict-Transport-Security" in path.read_text()
        ]
        assert senders == ["https.conf.template"]

    def test_only_health_and_api_are_proxied(self) -> None:
        locations = re.findall(r"^location (.+) \{", _directives("nginx/snippets/api.conf"), re.MULTILINE)
        assert locations == ["= /health", "/api/", "/"]

    def test_bootstrap_mode_does_not_serve_the_api(self) -> None:
        bootstrap = _directives("nginx/templates/bootstrap.conf.template")
        assert "api.conf" not in bootstrap
        assert "return 503;" in bootstrap


class TestScripts:
    def test_they_exist_and_are_strict(self) -> None:
        names = {path.name for path in SCRIPTS}
        assert {"deploy.sh", "restart.sh", "migrate.sh", "healthcheck.sh", "smoke-test.sh"} <= names
        assert "set -Eeuo pipefail" in _read("scripts/lib.sh")
        for name in names - {"lib.sh", "http.sh"}:
            assert "/lib.sh" in _read(f"scripts/{name}"), name

    @pytest.mark.parametrize("path", SCRIPTS, ids=lambda path: path.name)
    def test_no_destructive_or_secret_revealing_command(self, path: Path) -> None:
        code = "\n".join(line for line in path.read_text(encoding="utf-8").splitlines() if not line.startswith("#"))
        for forbidden in (
            "downgrade",
            "down -v",
            "volume rm",
            "prune",
            "DROP ",
            "dropdb",
            "TRUNCATE",
            "set -x",
            "eval ",
        ):
            assert forbidden not in code, forbidden
