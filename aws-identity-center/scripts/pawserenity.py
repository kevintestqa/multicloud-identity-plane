#!/usr/bin/env python3
"""
Pawserenity Bank cross-cloud IAM (Steps 01-12) — rebuild helper and verifier.

Standard library only. Shells out to the `aws`, `az` and `terraform` CLIs, so it uses
whatever credentials those tools are already signed in with.

  verify     Read-only, step-by-step checks (EC2 changes only ever use --dry-run).
  scim-sync  Entra -> AWS provision-on-demand for one group (+ optional member).
  access     grant / revoke a user's Operator access at the source of truth (Entra).
  bootstrap  Guided rebuild: terraform stage 1 -> manual IdC/SAML/SCIM steps ->
             SCIM sync -> terraform stage 2 -> verify.

Secrets (directory Admin password, SCIM token, user passwords) are never requested,
read or printed by this script.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.parse
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
TF_DIR = HERE.parent / "terraform"
GRAPH = "https://graph.microsoft.com/v1.0"

GROUPS = ["pawserenity_readonly_group", "pawserenity_operators_group", "pawserenity_admins_group"]
OPERATORS = "pawserenity_operators_group"
FORBIDDEN_ACTIONS = {"ec2:TerminateInstances", "ec2:CreateTags", "ec2:DeleteTags", "*", "ec2:*"}


# --------------------------------------------------------------------------- CLI helpers

class CliError(RuntimeError):
    pass


def run(cmd: list[str], timeout: int = 60, check: bool = True) -> subprocess.CompletedProcess:
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                          env={**os.environ, "AWS_PAGER": ""})
    if check and proc.returncode != 0:
        raise CliError((proc.stderr or proc.stdout).strip()[-400:])
    return proc


def aws(*args: str, region: str, profile: str | None = None) -> Any:
    cmd = ["aws", *args, "--region", region, "--output", "json"]
    if profile:
        cmd += ["--profile", profile]
    out = run(cmd).stdout
    return json.loads(out) if out.strip() else {}


def aws_dry_run(*args: str, region: str, profile: str) -> str:
    """Returns 'DryRunOperation', 'UnauthorizedOperation' or the raw error."""
    proc = run(["aws", *args, "--dry-run", "--region", region, "--profile", profile], check=False)
    text = proc.stderr + proc.stdout
    for code in ("DryRunOperation", "UnauthorizedOperation"):
        if code in text:
            return code
    return text.strip()[-200:] or f"exit {proc.returncode}"


def graph(method: str, path: str, body: dict | None = None) -> Any:
    cmd = ["az", "rest", "--method", method, "--url", f"{GRAPH}{path}"]
    if body is not None:
        cmd += ["--headers", "Content-Type=application/json", "--body", json.dumps(body)]
    out = run(cmd).stdout
    return json.loads(out) if out.strip() else {}


def q(value: str) -> str:
    return urllib.parse.quote(value, safe="")


# --------------------------------------------------------------------------- lookups

@dataclass
class Env:
    region: str
    directory: str
    core_name: str
    control_name: str
    permission_set: str
    entra_app_prefix: str
    user_upn: str | None
    operator_profile: str | None
    cache: dict = field(default_factory=dict)

    def memo(self, key: str, fn):
        if key not in self.cache:
            self.cache[key] = fn()
        return self.cache[key]

    # AWS
    def instance(self, name: str) -> dict:
        def find():
            r = aws("ec2", "describe-instances", "--filters", f"Name=tag:Name,Values={name}",
                    "Name=instance-state-name,Values=pending,running,stopping,stopped",
                    region=self.region)
            found = [i for res in r["Reservations"] for i in res["Instances"]]
            if len(found) != 1:
                raise CliError(f"expected 1 instance named {name}, found {len(found)}")
            return found[0]
        return self.memo(f"inst:{name}", find)

    def sso(self) -> dict:
        def find():
            r = aws("sso-admin", "list-instances", region=self.region)["Instances"]
            if not r:
                raise CliError("IAM Identity Center is not enabled")
            return r[0]
        return self.memo("sso", find)

    def aws_group_id(self, name: str) -> str:
        ids = self.sso()["IdentityStoreId"]
        alt = json.dumps({"UniqueAttribute": {"AttributePath": "displayName", "AttributeValue": name}})
        return self.memo(f"g:{name}", lambda: aws(
            "identitystore", "get-group-id", "--identity-store-id", ids,
            "--alternate-identifier", alt, region=self.region)["GroupId"])

    def aws_user_id(self, upn: str) -> str:
        ids = self.sso()["IdentityStoreId"]
        alt = json.dumps({"UniqueAttribute": {"AttributePath": "userName", "AttributeValue": upn}})
        return self.memo(f"u:{upn}", lambda: aws(
            "identitystore", "get-user-id", "--identity-store-id", ids,
            "--alternate-identifier", alt, region=self.region)["UserId"])

    def permission_set_arn(self) -> str:
        def find():
            inst = self.sso()["InstanceArn"]
            for arn in aws("sso-admin", "list-permission-sets", "--instance-arn", inst,
                           region=self.region)["PermissionSets"]:
                d = aws("sso-admin", "describe-permission-set", "--instance-arn", inst,
                        "--permission-set-arn", arn, region=self.region)["PermissionSet"]
                if d["Name"] == self.permission_set:
                    return arn
            raise CliError(f"permission set {self.permission_set} not found")
        return self.memo("ps", find)

    # Entra
    def entra_sp(self) -> dict:
        def find():
            flt = q(f"startswith(displayName,'{self.entra_app_prefix}')")
            r = graph("GET", f"/servicePrincipals?$filter={flt}"
                             "&$select=id,appId,displayName,appRoleAssignmentRequired,"
                             "preferredSingleSignOnMode,accountEnabled")["value"]
            if len(r) != 1:
                raise CliError(f"expected 1 Entra app starting '{self.entra_app_prefix}', found {len(r)}")
            return r[0]
        return self.memo("sp", find)

    def entra_group_id(self, name: str) -> str:
        def find():
            flt = q(f"displayName eq '{name}'")
            r = graph("GET", f"/groups?$filter={flt}&$select=id")["value"]
            if len(r) != 1:
                raise CliError(f"expected 1 Entra group {name}, found {len(r)}")
            return r[0]["id"]
        return self.memo(f"eg:{name}", find)

    def entra_user_id(self, upn: str) -> str:
        return self.memo(f"eu:{upn}", lambda: graph("GET", f"/users/{q(upn)}?$select=id")["id"])

    def entra_is_member(self, group: str, upn: str) -> bool:
        r = graph("POST", f"/users/{self.entra_user_id(upn)}/checkMemberGroups",
                  {"groupIds": [self.entra_group_id(group)]})
        return bool(r.get("value"))

    def sync_job(self) -> tuple[str, str]:
        def find():
            sp = self.entra_sp()["id"]
            jobs = graph("GET", f"/servicePrincipals/{sp}/synchronization/jobs")["value"]
            if not jobs:
                raise CliError("no SCIM provisioning job on the Entra app (Step 06)")
            job = jobs[0]["id"]
            rules = graph("GET", f"/servicePrincipals/{sp}/synchronization/jobs/{job}/schema")
            return job, rules["synchronizationRules"][0]["id"]
        return self.memo("job", find)


# --------------------------------------------------------------------------- verifier

@dataclass
class Result:
    step: int
    check: str
    status: str  # PASS / FAIL / WARN / SKIP
    detail: str = ""


class Verifier:
    ICON = {"PASS": "✅", "FAIL": "❌", "WARN": "⚠️ ", "SKIP": "⏭️ "}

    def __init__(self, env: Env, expect_revoked: bool, windows: bool):
        self.env = env
        self.expect_revoked = expect_revoked
        self.windows = windows
        self.results: list[Result] = []

    def add(self, step: int, check: str, ok: bool | None, detail: str = "", warn: bool = False):
        status = "SKIP" if ok is None else ("PASS" if ok else ("WARN" if warn else "FAIL"))
        self.results.append(Result(step, check, status, detail))

    def run_step(self, step: int):
        try:
            getattr(self, f"step{step:02d}")()
        except (CliError, KeyError, IndexError, subprocess.TimeoutExpired) as exc:
            self.add(step, "step prerequisites", False, str(exc)[:200])

    # -- Step 01: Managed AD
    def step01(self):
        dirs = aws("ds", "describe-directories", region=self.env.region)["DirectoryDescriptions"]
        d = next((x for x in dirs if x["Name"] == self.env.directory), None)
        self.add(1, f"directory {self.env.directory} exists", d is not None)
        if not d:
            return
        self.add(1, "directory Active", d["Stage"] == "Active", d["Stage"])
        self.add(1, "Standard edition", d.get("Edition") == "Standard", d.get("Edition", ""))
        self.add(1, "two DNS IPs", len(d.get("DnsIpAddrs", [])) == 2, ", ".join(d.get("DnsIpAddrs", [])))
        self.env.cache["directory"] = d

    # -- Step 02: PAWBANK-CORE01
    def step02(self):
        i = self.env.instance(self.env.core_name)
        self.add(2, "PAWBANK-CORE01 running", i["State"]["Name"] == "running", i["InstanceId"])
        self.add(2, "no public IP", "PublicIpAddress" not in i)
        self.add(2, "IMDSv2 required", i["MetadataOptions"]["HttpTokens"] == "required")
        prof = i.get("IamInstanceProfile", {}).get("Arn", "")
        self.add(2, "instance profile attached", "pawserenity_core_role" in prof, prof.split("/")[-1])
        info = aws("ssm", "describe-instance-information", "--filters",
                   f"Key=InstanceIds,Values={i['InstanceId']}", region=self.env.region)["InstanceInformationList"]
        ping = info[0]["PingStatus"] if info else "not registered"
        self.add(2, "SSM Online", ping == "Online", ping)
        if not self.windows:
            self.add(2, "Windows domain checks", None, "use --windows to run read-only PowerShell via SSM")
            return
        out = self._ssm_powershell(i["InstanceId"], [
            "(Get-CimInstance Win32_ComputerSystem).Domain",
            "Test-ComputerSecureChannel",
            f"nltest /dsgetdc:{self.env.directory} | Select-String 'completed successfully'",
        ])
        lines = [l.strip() for l in out.splitlines() if l.strip()]
        self.add(2, "joined to domain", bool(lines) and lines[0].lower() == self.env.directory, lines[0] if lines else out)
        self.add(2, "secure channel", len(lines) > 1 and lines[1] == "True")
        self.add(2, "DC discovery", "completed successfully" in out)

    def _ssm_powershell(self, instance_id: str, commands: list[str]) -> str:
        cid = aws("ssm", "send-command", "--instance-ids", instance_id,
                  "--document-name", "AWS-RunPowerShellScript", "--comment", "pawserenity verify (read-only)",
                  "--parameters", json.dumps({"commands": commands}), region=self.env.region)["Command"]["CommandId"]
        for _ in range(30):
            time.sleep(3)
            try:
                r = aws("ssm", "get-command-invocation", "--command-id", cid,
                        "--instance-id", instance_id, region=self.env.region)
            except CliError:
                continue
            if r["Status"] not in ("Pending", "InProgress", "Delayed"):
                return r.get("StandardOutputContent", "")
        return ""

    # -- Step 03: Identity Center
    def step03(self):
        org = aws("organizations", "describe-organization", region=self.env.region)["Organization"]
        self.add(3, "Organizations all features", org["FeatureSet"] == "ALL")
        s = self.env.sso()
        self.add(3, "organization IdC instance", s.get("Status", "ACTIVE") == "ACTIVE", s["InstanceArn"])
        self.add(3, "identity store", s["IdentityStoreId"].startswith("d-"), s["IdentityStoreId"])

    # -- Step 04: Entra enterprise app
    def step04(self):
        sp = self.env.entra_sp()
        self.add(4, "Entra enterprise app", True, f"{sp['displayName']} ({sp['id']})")
        self.add(4, "app enabled", sp["accountEnabled"] is True)
        self.add(4, "assignment required", sp["appRoleAssignmentRequired"] is True)

    # -- Step 05: SAML
    def step05(self):
        sp = self.env.entra_sp()
        self.add(5, "SAML SSO mode", sp.get("preferredSingleSignOnMode") == "saml",
                 str(sp.get("preferredSingleSignOnMode")))
        self.add(5, "identity source = external IdP", None, "not exposed by API — check IdC Settings")
        if self.env.user_upn:
            uid = self.env.aws_user_id(self.env.user_upn)
            self.add(5, "test user matched in IdC", bool(uid), uid)

    # -- Step 06: SCIM
    def step06(self):
        sp = self.env.entra_sp()["id"]
        jobs = graph("GET", f"/servicePrincipals/{sp}/synchronization/jobs")["value"]
        self.add(6, "SCIM provisioning job", bool(jobs))
        if jobs:
            st = jobs[0]["status"]["code"]
            self.add(6, "job not quarantined", st != "Quarantine", st)

    # -- Step 07: groups and assignments
    def step07(self):
        sp = self.env.entra_sp()["id"]
        assigned = {a["principalDisplayName"]: a for a in
                    graph("GET", f"/servicePrincipals/{sp}/appRoleAssignedTo")["value"]}
        for g in GROUPS:
            self.add(7, f"{g} in Entra", bool(self.env.entra_group_id(g)))
            self.add(7, f"{g} assigned to app", g in assigned)
            self.add(7, f"{g} provisioned to AWS", bool(self.env.aws_group_id(g)))
        upn = self.env.user_upn
        if not upn:
            self.add(7, "test user memberships", None, "pass --user-upn")
            return
        direct = [a for a in assigned.values()
                  if a["principalType"] == "User" and a["principalId"] == self.env.entra_user_id(upn)]
        self.add(7, "no direct user assignment", not direct)
        want_op = not self.expect_revoked
        self.add(7, f"Entra: in Operators = {want_op}", self.env.entra_is_member(OPERATORS, upn) == want_op)
        for g in ("pawserenity_readonly_group", "pawserenity_admins_group"):
            self.add(7, f"Entra: not in {g}", not self.env.entra_is_member(g, upn))
        if self.expect_revoked:
            return  # AWS-side membership is Step 12's job in revoked mode
        uid = self.env.aws_user_id(upn)
        r = aws("identitystore", "is-member-in-groups", "--identity-store-id", self.env.sso()["IdentityStoreId"],
                "--member-id", f"UserId={uid}", "--group-ids", *[self.env.aws_group_id(g) for g in GROUPS],
                region=self.env.region)["Results"]
        member = dict(zip(GROUPS, [x["MembershipExists"] for x in r]))
        self.add(7, "AWS: Operators only",
                 member == {"pawserenity_readonly_group": False, OPERATORS: True, "pawserenity_admins_group": False},
                 json.dumps(member))

    # -- Step 08: tags
    def step08(self):
        want = {"Project": "PawserenityBank", "Environment": "Production", "Application": "PawserenityCoreBanking"}
        i = self.env.instance(self.env.core_name)
        tags = {t["Key"]: t["Value"] for t in i.get("Tags", [])}
        self.add(8, "PAWBANK-CORE01 tags", all(tags.get(k) == v for k, v in want.items()))
        vols = [b["Ebs"]["VolumeId"] for b in i["BlockDeviceMappings"] if "Ebs" in b]
        vt = aws("ec2", "describe-volumes", "--volume-ids", *vols, region=self.env.region)["Volumes"]
        self.add(8, "EBS volume tags", all(
            {t["Key"]: t["Value"] for t in v.get("Tags", [])}.get("Project") == "PawserenityBank" for v in vt))
        c = self.env.instance(self.env.control_name)
        ct = {t["Key"]: t["Value"] for t in c.get("Tags", [])}
        self.add(8, "control is Project=OtherProject", ct.get("Project") == "OtherProject", c["InstanceId"])
        self.add(8, "control stopped", c["State"]["Name"] == "stopped", c["State"]["Name"], warn=True)

    # -- Step 09: permission set
    def step09(self):
        inst = self.env.sso()["InstanceArn"]
        ps = self.env.permission_set_arn()
        d = aws("sso-admin", "describe-permission-set", "--instance-arn", inst,
                "--permission-set-arn", ps, region=self.env.region)["PermissionSet"]
        self.add(9, "permission set exists", True, ps.split("/")[-1])
        self.add(9, "session PT1H", d.get("SessionDuration") == "PT1H", d.get("SessionDuration", ""))
        pol = json.loads(aws("sso-admin", "get-inline-policy-for-permission-set", "--instance-arn", inst,
                             "--permission-set-arn", ps, region=self.env.region)["InlinePolicy"] or "{}")
        actions = set()
        for st in pol.get("Statement", []):
            a = st.get("Action", [])
            actions |= set([a] if isinstance(a, str) else a)
        self.add(9, "no Terminate/CreateTags/DeleteTags/*", not (actions & FORBIDDEN_ACTIONS),
                 ", ".join(sorted(actions & FORBIDDEN_ACTIONS)))
        scoped = [s for s in pol.get("Statement", []) if "ec2:StopInstances" in s.get("Action", [])]
        self.add(9, "Start/Stop scoped to Project tag", bool(scoped) and
                 scoped[0].get("Condition", {}).get("StringEquals", {}).get("aws:ResourceTag/Project") == "PawserenityBank")
        managed = aws("sso-admin", "list-managed-policies-in-permission-set", "--instance-arn", inst,
                      "--permission-set-arn", ps, region=self.env.region)["AttachedManagedPolicies"]
        self.add(9, "no managed policies", not managed, ", ".join(m["Name"] for m in managed))
        acct = aws("sts", "get-caller-identity", region=self.env.region)["Account"]
        assigns = aws("sso-admin", "list-account-assignments", "--instance-arn", inst, "--account-id", acct,
                      "--permission-set-arn", ps, region=self.env.region)["AccountAssignments"]
        op = self.env.aws_group_id(OPERATORS)
        self.add(9, "assigned to Operators group",
                 any(a["PrincipalType"] == "GROUP" and a["PrincipalId"] == op for a in assigns))
        self.add(9, "no user-level assignments", not any(a["PrincipalType"] == "USER" for a in assigns))

    # -- Steps 10 / 11: operator session (dry-run only)
    def _operator_identity(self) -> str | None:
        try:
            return aws("sts", "get-caller-identity", region=self.env.region,
                       profile=self.env.operator_profile)["Arn"]
        except CliError:
            return None

    def step10(self):
        if self.expect_revoked:
            self.add(10, "positive test", None, "skipped in --expect-revoked mode (see Step 12)")
            return
        if not self.env.operator_profile:
            self.add(10, "operator session", None, "pass --operator-profile (after aws sso login)")
            return
        arn = self._operator_identity()
        self.add(10, "federated Operator session", bool(arn) and "AWSReservedSSO_" in arn,
                 arn or "no session — run aws sso login")
        if arn:
            iid = self.env.instance(self.env.core_name)["InstanceId"]
            r = aws_dry_run("ec2", "stop-instances", "--instance-ids", iid,
                            region=self.env.region, profile=self.env.operator_profile)
            self.add(10, "stop PAWBANK-CORE01 (dry-run) allowed", r == "DryRunOperation", r)

    def step11(self):
        if self.expect_revoked or not self.env.operator_profile or not self._operator_identity():
            self.add(11, "negative test", None, "needs a live operator session")
            return
        p = self.env.operator_profile
        cid = self.env.instance(self.env.control_name)["InstanceId"]
        core = self.env.instance(self.env.core_name)["InstanceId"]
        for label, args in [
            ("start control", ("ec2", "start-instances", "--instance-ids", cid)),
            ("stop control", ("ec2", "stop-instances", "--instance-ids", cid)),
            ("terminate control", ("ec2", "terminate-instances", "--instance-ids", cid)),
            ("terminate PAWBANK-CORE01", ("ec2", "terminate-instances", "--instance-ids", core)),
            ("re-tag control into boundary", ("ec2", "create-tags", "--resources", cid,
                                              "--tags", "Key=Project,Value=PawserenityBank")),
        ]:
            r = aws_dry_run(*args, region=self.env.region, profile=p)
            self.add(11, f"{label} denied", r == "UnauthorizedOperation", r)

    # -- Step 12: revocation
    def step12(self):
        if not self.expect_revoked:
            self.add(12, "revocation", None, "run with --expect-revoked after `access revoke`")
            return
        upn = self.env.user_upn
        if not upn:
            self.add(12, "revocation", None, "pass --user-upn")
            return
        self.add(12, "Entra: removed from Operators", not self.env.entra_is_member(OPERATORS, upn))
        ids = self.env.sso()["IdentityStoreId"]
        try:
            uid = self.env.aws_user_id(upn)
            r = aws("identitystore", "is-member-in-groups", "--identity-store-id", ids, "--member-id",
                    f"UserId={uid}", "--group-ids", self.env.aws_group_id(OPERATORS),
                    region=self.env.region)["Results"]
            self.add(12, "AWS: removed from Operators", not r[0]["MembershipExists"])
            u = aws("identitystore", "describe-user", "--identity-store-id", ids, "--user-id", uid,
                    region=self.env.region)
            self.add(12, "AWS user state", True, u.get("UserStatus", "unknown") + " (DISABLED is expected if Operators was the only path)")
        except CliError as exc:
            self.add(12, "AWS user lookup", True, f"user not present ({exc})")
        self.add(12, "Operators group + permission set preserved",
                 bool(self.env.aws_group_id(OPERATORS)) and bool(self.env.permission_set_arn()))
        if self.env.operator_profile:
            arn = self._operator_identity()
            self.add(12, "no Operator session obtainable", arn is None,
                     arn or "no credentials (run `aws sso logout` first so old cache can't pass)")

    # -- report
    def report(self) -> int:
        print(f"\n{'Step':<5} {'':<3} {'Check':<44} Detail")
        print("-" * 100)
        for r in self.results:
            print(f"{r.step:<5} {self.ICON[r.status]:<3} {r.check:<44} {r.detail[:60]}")
        counts = {s: sum(r.status == s for r in self.results) for s in self.ICON}
        print("-" * 100)
        print("  ".join(f"{s}={n}" for s, n in counts.items()))
        return 1 if counts["FAIL"] else 0


# --------------------------------------------------------------------------- actions

def scim_sync(env: Env, group: str, member_upn: str | None) -> list[str]:
    """Provision one group (and optionally one member) on demand. Returns export steps."""
    sp = env.entra_sp()["id"]
    job, rule = env.sync_job()
    members = [{"objectId": env.entra_user_id(member_upn), "objectTypeName": "User"}] if member_upn else []
    body = {"parameters": [{"ruleId": rule, "subjects": [{
        "objectId": env.entra_group_id(group), "objectTypeName": "Group", "links": {"members": members}}]}]}
    r = graph("POST", f"/servicePrincipals/{sp}/synchronization/jobs/{job}/provisionOnDemand", body)
    value = r.get("value")
    value = json.loads(value) if isinstance(value, str) else value
    steps = []
    for item in value if isinstance(value, list) else [value]:
        for s in (item or {}).get("provisioningSteps", []):
            if s["name"].startswith("EntryExport") or "Deactivate" in s["name"] or s["status"] != "Success":
                steps.append(f"{s['name']} | {s['status']} | {s['description'][:90]}")
    return steps


def access(env: Env, action: str, upn: str):
    gid = env.entra_group_id(OPERATORS)
    uid = env.entra_user_id(upn)
    if action == "grant":
        run(["az", "ad", "group", "member", "add", "--group", gid, "--member-id", uid], check=False)
        # A re-enabled user needs a second group pass before the membership lands (seen in Step 07).
        passes = 2
    else:
        run(["az", "ad", "group", "member", "remove", "--group", gid, "--member-id", uid], check=False)
        passes = 1
    print(f"Entra: {upn} {'added to' if action == 'grant' else 'removed from'} {OPERATORS}")
    for n in range(passes):
        for line in scim_sync(env, OPERATORS, upn):
            print(f"  sync {n + 1}: {line}")
        if n + 1 < passes:
            time.sleep(10)
    if action == "revoke":
        print("Existing role sessions stay valid until they expire (PT1H). "
              "Run `aws sso logout` before testing a fresh session.")


def terraform(*args: str, timeout: int = 3600):
    print(f"\n$ terraform {' '.join(args)}")
    proc = subprocess.run(["terraform", f"-chdir={TF_DIR}", *args], timeout=timeout)
    if proc.returncode != 0:
        sys.exit(f"terraform {args[0]} failed")


def pause(msg: str):
    print(f"\n>>> MANUAL STEP\n{msg}")
    input("Press Enter when done... ")


def bootstrap(env: Env, upn: str | None):
    if "TF_VAR_directory_admin_password" not in os.environ:
        sys.exit("Set TF_VAR_directory_admin_password in your shell first (it is never read by this script).")
    terraform("init", "-input=false")
    terraform("apply", "-var", "enable_account_assignment=false")

    pause("Step 03: IAM Identity Center > Enable (organization instance, single region) — skip if it exists.\n"
          "Step 04: Entra > Enterprise apps > New > 'AWS IAM Identity Center' gallery app;\n"
          "         put its service principal object ID in terraform.tfvars and re-run bootstrap if it changed.\n"
          "Step 05: exchange SAML metadata (IdC Settings > Identity source > External identity provider).\n"
          "Step 06: IdC > Enable automatic provisioning; paste SCIM endpoint + token into the Entra app\n"
          "         Provisioning (scope: assigned users and groups), set Provisioning Status On.")

    for g in GROUPS:
        print(f"SCIM provision-on-demand: {g}")
        for line in scim_sync(env, g, upn if (upn and g == OPERATORS) else None):
            print(f"  {line}")

    terraform("apply", "-var", "enable_account_assignment=true")
    print("\nRebuild finished. Next: `aws sso login --profile pawserenity-operator`, then "
          "`pawserenity.py verify --windows --operator-profile pawserenity-operator --user-upn <upn>`.")


# --------------------------------------------------------------------------- main

def parse_steps(spec: str) -> list[int]:
    steps: set[int] = set()
    for part in spec.split(","):
        if "-" in part:
            a, b = part.split("-")
            steps |= set(range(int(a), int(b) + 1))
        else:
            steps.add(int(part))
    return sorted(g for g in steps if 1 <= g <= 12)


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--region", default="us-east-1")
    p.add_argument("--directory", default="corp.pawserenitybank.com")
    p.add_argument("--core-instance", default="PAWBANK-CORE01")
    p.add_argument("--control-instance", default="NOT-PAWSERENITY-TEST01")
    p.add_argument("--permission-set", default="pawserenity_operator_permset")
    p.add_argument("--entra-app-prefix", default="AWS IAM Identity Center",
                   help="matched with startswith(); the gallery app name has a suffix")
    p.add_argument("--user-upn", help="test operator, e.g. test.operator@<your-domain>")
    p.add_argument("--operator-profile", help="AWS CLI SSO profile for pawserenity_operator_permset")
    sub = p.add_subparsers(dest="cmd", required=True)

    v = sub.add_parser("verify", help="read-only step checks")
    v.add_argument("--steps", default="1-12", help="e.g. 1-12, 7,9, 10-11")
    v.add_argument("--expect-revoked", action="store_true", help="Step 12 end state")
    v.add_argument("--windows", action="store_true", help="read-only PowerShell domain checks via SSM")

    s = sub.add_parser("scim-sync", help="provision one Entra group on demand")
    s.add_argument("--group", default=OPERATORS, choices=GROUPS)
    s.add_argument("--member-upn")

    a = sub.add_parser("access", help="grant/revoke Operator access in Entra + sync")
    a.add_argument("action", choices=["grant", "revoke"])

    sub.add_parser("bootstrap", help="guided terraform + manual + SCIM rebuild")

    args = p.parse_args()
    env = Env(args.region, args.directory, args.core_instance, args.control_instance,
              args.permission_set, args.entra_app_prefix, args.user_upn, args.operator_profile)

    if args.cmd == "verify":
        ver = Verifier(env, args.expect_revoked, args.windows)
        for g in parse_steps(args.steps):
            ver.run_step(g)
        return ver.report()
    if args.cmd == "scim-sync":
        for line in scim_sync(env, args.group, args.member_upn):
            print(line)
        return 0
    if args.cmd == "access":
        if not args.user_upn:
            sys.exit("--user-upn is required")
        access(env, args.action, args.user_upn)
        return 0
    if args.cmd == "bootstrap":
        bootstrap(env, args.user_upn)
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
