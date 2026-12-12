# Entra ID → AWS IAM Identity Center

Pawserenity Bank manages AWS access entirely from **Microsoft Entra ID**. People and groups live in Entra, sign in to AWS over **SAML**, are synced into AWS with **SCIM**, and are authorized by **resource tags (ABAC)**. Revoking access is one change in Entra.

![Architecture](../docs/architecture.svg)

See [DECISIONS.md](DECISIONS.md) for every principal and the 21 design decisions behind this build.

---

## What this demonstrates

| Capability | How it was proven |
|---|---|
| **Federated sign-in** — no AWS passwords or access keys for people | The test user signs in to the AWS access portal and CLI through Entra; CloudTrail records `EXTERNAL_IDP` authentication |
| **Automated lifecycle (SCIM)** | Users, groups and memberships created in Entra appear in AWS automatically; a pre-existing AWS user was *matched*, not duplicated |
| **Group-based access only** | Direct user assignments removed; access comes solely from membership in `pawserenity_operators_group` |
| **Least privilege with ABAC** | Operators can Start/Stop/Reboot only instances tagged `Project=PawserenityBank` + `Environment=Production`; no Terminate, no tag editing |
| **Deny is tested, not assumed** | The same session against a control instance (`Project=OtherProject`) returns `UnauthorizedOperation` for every action |
| **Per-person accountability** | Every action through the shared role is attributed in CloudTrail to the individual (`…/pawserenity_operator_permset/test.operator`) |
| **Single-change revocation** | Removing the user from one Entra group blocks sign-in (`AADSTS50105`) and disables the AWS user via SCIM; nothing in AWS is touched |
| **Private-by-default infrastructure** | No internet gateway, NAT, bastion or inbound rules; servers are managed through Systems Manager over VPC endpoints |

---

## How access flows

1. **Entra ID** holds the user and three security groups: Operators, ReadOnly, Admins.
2. The **AWS IAM Identity Center** enterprise app in Entra requires assignment and only accepts groups.
3. **SCIM 2.0** pushes users, groups and memberships one way into Identity Center.
4. **SAML 2.0** handles sign-in. Identity Center maps the Operators group to the **pawserenity_operator_permset** permission set (inline policy, 1-hour sessions).
5. The user receives temporary credentials for an auto-provisioned IAM role.
6. The policy allows EC2 power actions **only** where the resource's tags match: `PAWBANK-CORE01` is allowed, `NOT-PAWSERENITY-TEST01` is denied.

**Infrastructure (us-east-1)**

- Dedicated VPC `10.30.0.0/16` with two private subnets across AZs and a local-only route table.
- **AWS Managed Microsoft AD** (`corp.pawserenitybank.com`) for the bank's legacy server domain, kept separate from workforce identity in Entra.
- **PAWBANK-CORE01**: Windows Server, domain-joined, managed only through SSM Session Manager / Fleet Manager.
- **Interface VPC endpoints** for `ssm`, `ssmmessages`, `ec2messages` and `ds`: a private management path that is cheaper than a NAT gateway and has a smaller attack surface.
- A **negative control** instance in the default VPC, tagged for another project and kept stopped.

### The Operator policy

```json
{
  "Sid": "OperatePawserenityBankInstances",
  "Effect": "Allow",
  "Action": ["ec2:StartInstances", "ec2:StopInstances", "ec2:RebootInstances"],
  "Resource": "arn:aws:ec2:us-east-1:<account-id>:instance/*",
  "Condition": {
    "StringEquals": {
      "aws:ResourceTag/Project": "PawserenityBank",
      "aws:ResourceTag/Environment": "Production"
    }
  }
}
```

Plus `Describe*` on `*` for visibility. Deliberately **absent**: `TerminateInstances`, and `CreateTags`/`DeleteTags`. Without the tag block, an operator could re-tag the control instance into scope and escape the boundary. Full policy: [`policies/operator-policy.json`](policies/operator-policy.json).

---

## Build steps

The verifier checks each step by number (`verify --steps 1-12`).

| Step | Item | How |
|---|---|---|
| 1 | VPC, 2 private subnets, local-only route table, Managed AD (Standard) | Terraform |
| 2 | Endpoints (ssm, ssmmessages, ec2messages, ds), SGs, EC2 role, PAWBANK-CORE01, SSM domain join | Terraform |
| 3 | Enable IAM Identity Center (organization instance) | **Manual**: there is no API to create it; Terraform reads it |
| 4 | Entra gallery app "AWS IAM Identity Center" | **Manual** (its object ID goes in `terraform.tfvars`) |
| 5 | SAML metadata exchange, identity source = external IdP | **Manual** |
| 6 | Automatic provisioning: SCIM endpoint + token | **Manual**: the token is never handled by code |
| 7 | Entra groups, Operators membership, group → app assignments | Terraform (`azuread`) |
| 7 | Push groups to AWS | `pawserenity.py scim-sync` / `bootstrap` |
| 8 | Canonical tags (provider `default_tags`), control instance (stopped) | Terraform |
| 9 | Permission set, inline policy, group account assignment | Terraform (assignment = stage 2) |
| 10–11 | Allow / deny proof | `pawserenity.py verify --operator-profile …` (dry-run only) |
| 12 | Revoke at the source of truth | `pawserenity.py access revoke`, then `verify --expect-revoked` |

**Why two Terraform stages?** The account assignment needs the AWS group ID of `pawserenity_operators_group`, which only exists after SCIM has provisioned the group from Entra. Stage 1 runs with `enable_account_assignment=false`; stage 2 sets it to `true`.

```text
terraform/              AWS + Entra resources (aws ~> 6.0, azuread ~> 3.0)
scripts/pawserenity.py  verify · scim-sync · access grant|revoke · bootstrap   (stdlib only; uses aws/az/terraform CLIs)
policies/               the Operator permission-set policy
```

## Prerequisites

- Signed in: `aws` (admin for the account), `az login` (an Entra admin who can manage groups and app assignments), Terraform ≥ 1.6, Python ≥ 3.9.
- `cp terraform/terraform.tfvars.example terraform/terraform.tfvars` and fill in the tenant ID, the app's service principal object ID and its `User` app role ID.
- `export TF_VAR_directory_admin_password='…'`. Never put it in a file. It **is** stored in Terraform state, so keep state local and private (or use an encrypted remote backend).

## Build from scratch

```bash
cd aws-identity-center
python3 scripts/pawserenity.py --user-upn test.operator@<domain> bootstrap
```

`bootstrap` runs stage 1 (~30–45 min, mostly Managed AD), pauses for the manual steps 3–6, provisions the three groups via SCIM, runs stage 2, then tells you to verify.

## Day-to-day

```bash
S=scripts/pawserenity.py; U=test.operator@<domain>

python3 $S --user-upn $U verify                                   # steps 1–9 + 12 (read-only)
python3 $S --user-upn $U verify --windows                         # + domain checks via SSM Run Command
aws sso login --profile pawserenity-operator                      # as the test user, in a private window
python3 $S --user-upn $U --operator-profile pawserenity-operator verify --steps 10-11

python3 $S --user-upn $U access grant                             # add to Operators in Entra + SCIM sync ×2
python3 $S --user-upn $U access revoke                            # remove + sync (AWS user is disabled if it was the only path)
aws sso logout
python3 $S --user-upn $U --operator-profile pawserenity-operator verify --expect-revoked
```

`verify` prints a ✅ / ❌ / ⚠️ / ⏭️ table and exits non-zero if anything fails, so it can run as a CI check. Against the live environment it passed 51 of 51 checks.

## Teardown

```bash
cd terraform && terraform destroy
```

Then manually: disable automatic provisioning and delete the Entra gallery app, and (optionally) delete the IAM Identity Center instance. Remove the `pawserenity-operator` profile and `sso-session pawserenity` from `~/.aws/config`.

## What I'd harden next

- Move workloads into a member account; keep the management account for org and billing only.
- Replace the long-lived automation IAM user with Identity Center access.
- Customer-managed KMS key for Identity Center.
- Lower the SCIM accidental-deletion threshold and add a notification address.
- Permission sets for the ReadOnly and Admins groups; add SSM access to Operators.
- Conditional Access and PIM (Entra ID P2) for just-in-time elevation of the Admins group.
