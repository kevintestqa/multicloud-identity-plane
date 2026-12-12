# Multicloud Identity Plane: Entra ID across AWS, Azure and GCP

**Pawserenity Bank** (a fictional bank) runs workloads in three clouds but wants **one identity plane**. Microsoft Entra ID is the single source of truth: people and groups are managed there, and access to AWS accounts and multi-cloud servers follows from group membership. Granting or revoking access is one change in Entra.

Both environments were built by hand, tested against allow *and* deny cases, then captured as **Terraform + Python** so they can be rebuilt or verified from code.

![Architecture](docs/architecture.svg)

## Diagrams

The diagram above is the technical view. Two more versions tell the same story for different readers:

| Audience | File | Focus |
|---|---|---|
| Hiring manager / engineers | [`docs/architecture.svg`](docs/architecture.svg) | Architecture, authorization logic, allow/deny proof |
| Hiring manager / engineers | [`docs/architecture-arc.svg`](docs/architecture-arc.svg) | GCP → Azure Arc → Entra: onboarding, Entra join, group RBAC |
| Recruiters | [`docs/overview-recruiter.svg`](docs/overview-recruiter.svg) | What was built, in plain language, plus the skills used |
| Executives | [`docs/overview-executive.svg`](docs/overview-executive.svg) | Before/after, outcomes and risk reduction |

PNG versions (2400px wide) sit next to each SVG for LinkedIn and slides. Service icons are the official AWS, Microsoft Azure, Microsoft Entra and Google Cloud architecture icons, used as their providers intend for architecture diagrams; they are trademarks of their owners.

## Projects

| | What it shows | Stack |
|---|---|---|
| [**aws-identity-center/**](aws-identity-center/) | Entra → AWS IAM Identity Center with SAML sign-in, SCIM provisioning and tag-based (ABAC) least privilege. A private VPC with Managed Microsoft AD and an SSM-only Windows server. | AWS IAM Identity Center · EC2 · VPC endpoints · Directory Service · SSM · CloudTrail · Entra ID · Microsoft Graph |
| [**azure-arc-gcp/**](azure-arc-gcp/) | A Windows Server in GCP onboarded to Azure Arc, Entra-joined, with RDP sign-in controlled by an Entra group and Azure RBAC. | GCP Compute Engine · Azure Arc · Azure RBAC · Entra ID |

## Highlights

- **No standing credentials for people.** AWS access is SAML federation with 1-hour sessions; server sign-in uses Entra accounts. No IAM users or shared local admins for humans.
- **Lifecycle automation.** SCIM pushes users, groups and memberships from Entra into AWS, matching an existing user rather than duplicating it.
- **Least privilege you can prove.** Operators can start, stop and reboot only instances tagged `Project=PawserenityBank` + `Environment=Production`. Tag editing is blocked so nobody can re-tag a resource into scope. A control instance proves the deny path.
- **Single-change revocation.** Removing one Entra group membership blocks AWS sign-in and disables the AWS user; removing one role assignment blocks server login. Nothing else is touched.
- **Accountability through shared roles.** CloudTrail attributes every action on the shared Operator role to the individual who signed in.
- **Private by default.** No internet gateway, NAT, bastion or inbound rules in the AWS VPC; servers are managed through Systems Manager over VPC endpoints.
- **Infrastructure as code.** Two-stage Terraform per project (aws, azurerm, azuread, google providers), a stdlib-only Python verifier that prints a ✅/❌ table per build step and exits non-zero on failure, and clear notes on what has to stay manual (Identity Center enablement, SAML metadata, SCIM token, passwords).

## Repo layout

```text
aws-identity-center/
  README.md            how access flows, build steps, how to run
  DECISIONS.md         every principal + 21 design decisions with trade-offs
  terraform/           VPC, endpoints, Managed AD, EC2, Identity Center, Entra groups
  scripts/             pawserenity.py: verify · scim-sync · access grant|revoke · bootstrap
  policies/            Operator permission-set policy
azure-arc-gcp/
  README.md
  terraform/           GCP VM + firewall, Arc onboarding, Entra join, group RBAC
  scripts/             cleanup of stale Arc machines and Entra devices
docs/                  diagrams for three audiences (SVG + PNG)
```

## Security notes

- No secrets or Terraform state in this repo. Passwords and the SCIM token are entered by hand; `*.tfvars` and state are git-ignored.
- Account, tenant and subscription IDs are supplied through `terraform.tfvars`; none are published here.
- Known deviation, documented in [DECISIONS.md](aws-identity-center/DECISIONS.md): the AWS permission set is assigned in the management account because the org has a single account.

---

*Pawserenity Bank is a fictional bank used for this project.*
