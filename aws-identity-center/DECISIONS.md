# Pawserenity Bank Cross-Cloud IAM — Principals & Architecture Decisions

This file explains **who** (which principals) can do **what**, and **why** the environment was built the way it was. Step numbers match the build steps in [README.md](README.md).

---

## 1. Identity & authorization chain

```text
Microsoft Entra ID                                ← source of truth for people & groups
   │  user: test.operator  ──member of──►  group: pawserenity_operators_group
   │
   │  Enterprise app "AWS IAM Identity Center"  (assignment required; groups assigned)
   │      ├── SAML 2.0  ──────────────► authentication   (Step 5)
   │      └── SCIM 2.0  ──────────────► user/group sync  (Steps 6–7)
   ▼
AWS IAM Identity Center (organization instance)
   │  group pawserenity_operators_group  ──assigned──►  permission set pawserenity_operator_permset
   ▼
AWS account
   │  role AWSReservedSSO_pawserenity_operator_permset_…   (auto-provisioned, 1h session)
   ▼
EC2 instances where  Project=PawserenityBank  AND  Environment=Production   (Step 8 tags)
   ✅ PAWBANK-CORE01        ❌ NOT-PAWSERENITY-TEST01 (Project=OtherProject)
```

**Authentication** happens in Entra. **Identity lifecycle** (create, disable, group membership) flows one way, Entra → AWS, via SCIM. **Authorization** is decided in AWS by the permission set + resource tags.

---

## 2. Principals

### Microsoft Entra ID

| Principal | Type | Purpose | Notes |
|---|---|---|---|
| Tenant Global Admin (external account) | User (admin) | Ran Graph / `az` operations: groups, app assignments, provisioning | Owner on the Azure subscription as well |
| Operator admin account | User (admin) | Day-to-day admin account in the Entra portal | Global Admin; cannot assign Azure roles (Contributor) |
| **test.operator** | User | The test "bank operator" | givenName/surname set so SCIM could match the pre-existing AWS user |
| scimtest | User | SCIM smoke test (Step 6) | Remove once provisioning is proven |
| AWS IAM Identity Center | Enterprise app / service principal | SAML relying party + SCIM provisioning target | App role **User** used for assignments |
| **pawserenity_operators_group** | Security group | Operational access | test.operator is a **direct** member (nested groups don't sync) |
| pawserenity_readonly_group | Security group | Future read-only access | Empty, provisioned, no permission set yet |
| pawserenity_admins_group | Security group | Future scoped admin | Empty, provisioned — **not** AdministratorAccess |
| pawserenity_scim_test_group | Security group | Group-sync smoke test (Step 6) | Remove once provisioning is proven |

### AWS

| Principal | Type | Purpose | Notes |
|---|---|---|---|
| IAM user `Cloud` | IAM user | Build/verify automation (CLI/API) | Long-lived credential — build only; humans should use Identity Center |
| test.operator | Identity Center user | SCIM-managed mirror of the Entra user | `ExternalId` = Entra object ID |
| pawserenity_*_group (3 groups) | Identity Center groups | SCIM-managed mirrors of the Entra groups | Edit in Entra only |
| **pawserenity_operator_permset** | Permission set | Start/Stop/Reboot tagged Pawserenity EC2; Describe-only elsewhere | Inline policy, PT1H, no managed policies |
| `AWSReservedSSO_pawserenity_operator_permset_…` | IAM role (IdC-managed) | What test.operator actually assumes | **Never edit directly** — change the permission set and re-provision |
| `pawserenity_core_role` | IAM role + instance profile | PAWBANK-CORE01's machine identity | `AmazonSSMManagedInstanceCore` + `AmazonSSMDirectoryServiceAccess` |
| `corp.pawserenitybank.com` \Admin | Managed AD account | Domain admin for the legacy bank domain | Password held by the user only, never stored |
| Service-linked roles (SSO, Directory Service, SSM) | AWS-managed | Let AWS services act in the account | Created automatically |

---

## 3. Architecture decisions

Format: **decision** — why — trade-off / follow-up.

**D1. Dedicated Pawserenity VPC in us-east-1 (`10.30.0.0/16`)** — No Pawserenity VPC existed; the only candidate (`liberdade-vpc01`) is in sa-east-1 and belongs to another project. A dedicated VPC makes the tag boundary honest (D11). — Slight duplication of networking.

**D2. Private subnets only — no IGW, no NAT** — A core banking server should have no internet path. — Requires VPC endpoints for management (D3).

**D3. SSM via interface endpoints (`ssm`, `ssmmessages`, `ec2messages`) + `ds` endpoint** — Enables Session Manager / Fleet Manager RDP without public IPs, bastions or NAT. Cheaper and smaller attack surface than a NAT gateway. — Endpoints cost ~$0.01/hr each per AZ; only deployed in subnet A.

**D4. Avoid `us-east-1e` (use1-az3)** — Limited service/instance availability in that AZ. Subnets in use1-az2 and use1-az4.

**D5. AWS Managed Microsoft AD (Standard) for `corp.pawserenitybank.com`** — Simulates the bank's legacy on-prem domain; PAWBANK-CORE01 is domain-joined. It is **not** the Identity Center identity source — workforce identity comes from Entra (D6). Keeps "legacy server auth" and "cloud console access" as separate concerns.

**D6. IAM Identity Center organization instance, single region, AWS-owned key** — Organization instance is required for multi-account permission-set assignment; single region and AWS-owned KMS key keep the build simple. — Customer-managed KMS key is the hardening option.

**D7. Entra ID as external IdP (SAML) + SCIM provisioning** — One source of truth for people; joiner/mover/leaver handled in Entra and pushed to AWS. Avoids maintaining users in two places.

**D8. Match, don't duplicate** — test.operator was created manually in AWS before SCIM. Entra's givenName/surname were filled in so SCIM matched on userName and adopted the existing AWS user (same `UserId`) instead of creating a duplicate.

**D9. "Assignment required" + provisioning scope "assigned users and groups only"** — Only explicitly assigned principals can sign in or be provisioned. Prevents syncing the whole tenant.

**D10. Group-based access; direct user assignment removed (Step 7)** — Access is granted by group membership, not per-user. Verified consequence: removing test.operator from their only assigned group **disabled** the AWS user on the next sync — revocation is automatic. — Restoring needed a second group sync for membership to reappear.

**D11. Tags as the authorization boundary (ABAC)** — `Project=PawserenityBank` + `Environment=Production` decide which instances Operators may act on. Only resources **dedicated** to Pawserenity were tagged; shared/unrelated S3 buckets and secrets were deliberately left untagged.

**D12. Negative control resource `NOT-PAWSERENITY-TEST01`** — Proves the boundary denies, not just allows. Placed in the **default VPC** (not the Pawserenity VPC) with `Project=OtherProject`, no public IP, IMDSv2, and kept **stopped** (~$0.65/mo).

**D13. Least-privilege Operator permission set** — Describe on `*` (EC2 Describe APIs don't support resource-level scoping); Start/Stop/Reboot only on tagged instances; **no** Terminate, **no** CreateTags/DeleteTags (otherwise an operator could re-tag the control instance into scope), **no** SSM yet (deliberately deferred to a later iteration). 1-hour sessions. IAM policy simulation confirmed every allow/deny.

**D14. Single-account org: permission set assigned in the management account** — The org has only one account, which is the management account. — **Deviation from AWS best practice**; in production, workloads and permission-set assignments belong in member accounts, and the management account is reserved for org/billing administration.

**D15. Group assignment to the enterprise app via Microsoft Graph** — The tenant has no Entra ID P1 licence, so the portal can't assign groups to apps. `appRoleAssignedTo` via Graph works regardless. — In production, P1 would normally be present.

**D16. Secrets never leave the user** — Managed AD Admin password, user passwords and the SCIM bearer token were generated/entered by the user (or into `chmod 600` files) and never shown in chat, screenshots or the repo. No personal identifiers, account IDs or IPs are published in this repo.

**D17. SCIM accidental-deletion prevention on (threshold 500)** — Guards against a mass deprovision. — Follow-up: lower to ~5 and add a notification email for a tenant this small.

**D18. Keep the environment running while building** — Many cross-dependencies (directory DNS IPs, domain join, SAML metadata, SCIM token). Rebuilding mid-build costs more time than the ~$0.22/hr run cost. Teardown order is in README.md.

**D19. Operator actions run only through a federated CLI session (Step 10)** — Profile `pawserenity-operator` uses IAM Identity Center (`aws sso login` → Entra) and short-lived role credentials; no access keys. Admin credentials (`Cloud`) were used **only** for independent verification (SSM health, CloudTrail), never for the operation being tested. CloudTrail attributes each action to `AWSReservedSSO_pawserenity_operator_permset_…/test.operator@…`, giving per-person accountability through a shared role.

**D20. Prove denial, not just access (Step 11)** — The same Operator session was tested against the control instance: start/stop/reboot/terminate and tag changes all returned `UnauthorizedOperation` (implicit deny — no Allow matches `Project=OtherProject`). Dry-run was used for every destructive action; only a harmless real `start` on the control was attempted. Visibility (`Describe*` on `*`) is intentionally broader than control. Authentication success + authorization denial is the expected, correct outcome.

**D21. Revoke at the source of truth only (Step 12)** — Access was removed by changing **one thing**: test.operator's membership of `pawserenity_operators_group` in Entra. The AWS group, permission set, account assignment and policy were left intact so they keep working for everyone else. Because "assignment required" is on and Operators was test.operator's only path, Entra now blocks sign-in (AADSTS50105) and SCIM disabled the AWS user — authentication *and* authorization are both gone. — Already-issued role sessions stay valid until their 1-hour `PT1H` expiry; short session duration bounds that window. For emergency revocation, disable the user in Entra and/or revoke active sessions in IAM Identity Center.

---

## 4. Open items / hardening backlog

- Move workloads to a member account (D14).
- Replace IAM user `Cloud` with Identity Center access for humans; scope or rotate its keys.
- Customer-managed KMS key for Identity Center (D6).
- Lower the SCIM deletion threshold + notification email (D17).
- Permission sets for ReadOnly and Admins groups (next iteration).
- Remove the Step 6 test objects (scimtest, pawserenity_scim_test_group) once no longer needed — in Entra, not AWS.
