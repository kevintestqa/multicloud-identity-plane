# GCP Windows Server → Azure Arc, with Entra ID login

Pawserenity Bank runs a Windows Server in **Google Cloud** but manages it from **Azure** and lets staff sign in to it with their **Microsoft Entra ID** accounts. No local accounts are shared, and access is granted and revoked through an Entra group.

```text
GCP (us-central1)                      Azure (eastus)                         Microsoft Entra ID
┌──────────────────────────┐   Arc     ┌──────────────────────────────┐       ┌─────────────────────────────┐
│ pawserenity-vm           │ ────────► │ pawserenity_rg               │       │ pawserenity_arc_users_group │
│ Windows Server 2025      │  agent    │  Arc-enabled server          │ ◄──── │  └─ test.operator           │
│ RDP from one /32 only    │           │  └─ AADLoginForWindows ext.  │ RBAC  │                             │
│ startup script onboards  │           │  Virtual Machine User Login  │       │ device: Entra-joined        │
└──────────────────────────┘           │   → assigned to the group    │       └─────────────────────────────┘
                                       └──────────────────────────────┘
```

## What this demonstrates

| Capability | How it was proven |
|---|---|
| **Multi-cloud server management** | A GCP VM appears in Azure as an Arc-enabled server with its own managed identity |
| **Entra join of a non-Azure VM** | The `AADLoginForWindows` extension joins it to Entra; the device shows `AzureAdJoined = YES` |
| **Cloud-identity RDP** | Users sign in over RDP as `azuread\<user>` with their Entra credentials; they land as standard users, not admins |
| **RBAC controls the login** | `Virtual Machine User Login` granted → sign-in works; removed → refused; restored → works |
| **Group-based access** | The role sits on `pawserenity_arc_users_group`; adding or removing a member grants or revokes access with no direct assignments |
| **Revocation without collateral** | Removing only the group's role assignment blocks new sign-ins while the user, group, device, Arc resource and extension stay intact |

## Build steps

| Step | Item | How |
|---|---|---|
| 1 | Windows Server 2025 VM in GCP, RDP firewall rule restricted to one /32 | Terraform (`gcp.tf`) |
| 2 | Resource group, short-lived onboarding service principal, Arc onboarding | Terraform (`azure.tf`) + startup script |
| 3 | Entra join (`AADLoginForWindows`) | Terraform, stage 2 |
| 4 | Entra test user | **Manual** (users and passwords are never in code) |
| 5–6 | `pawserenity_arc_users_group` group, membership, `Virtual Machine User Login` on the Arc machine | Terraform (`entra.tf`, `azure.tf`) |
| 7 | Revoke | `grant_group_login = false`, apply |

| File | What it manages |
|---|---|
| `terraform/gcp.tf` | The VM (e2-standard-2, 50 GB pd-balanced, shielded vTPM) and the `pawserenity-firewall-rdp` rule |
| `terraform/azure.tf` | Resource group, onboarding identity (Azure Connected Machine Onboarding on the RG only), and in stage 2 the Entra-join extension and group role assignment |
| `terraform/entra.tf` | The login group and its direct members |
| `terraform/templates/arc-onboard.ps1.tftpl` | GCP startup script: installs the Connected Machine agent and runs `azcmagent connect` on first boot; does nothing once connected |
| `scripts/cleanup-stale.sh` | Removes a leftover Arc machine and Entra device after the VM is deleted (asks before deleting) |

## Run it

Two stages, because the Arc machine only exists after the agent has connected:

```sh
cd terraform
cp terraform.tfvars.example terraform.tfvars        # project, your IP/32, subscription, tenant, users
terraform init
terraform apply                                     # stage 1: the VM boots and onboards itself (~10 min)

az connectedmachine list -g pawserenity_rg -o table    # wait for Connected
# set enable_arc_config = true in terraform.tfvars
terraform apply                                     # stage 2: Entra join + group login role
```

Then:

1. Set a local admin password in your own terminal: `terraform output reset_password_command`. It is shown once and never stored.
2. Add `terraform output hosts_entry` to `/etc/hosts`. Entra RDP needs the VM's hostname, not its IP.
3. Connect with an `.rdp` file containing `enablerdsaadauth:i:1` and sign in as `azuread\<user>@<domain>`. Some Mac Windows App versions have no Entra checkbox, and the file setting works around that.

Run as an account that can create role assignments (subscription Owner or User Access Administrator); Contributor is not enough.

## Design notes

- **Least-privilege onboarding.** The service principal used by `azcmagent connect` can only create Arc machines in one resource group.
- **Short-lived onboarding secret.** It reaches the VM through GCP instance metadata, which project viewers can read, so it expires after `onboarding_secret_hours` (default 24). To rebuild the VM later, run `terraform apply -replace=time_offset.pawserenity_onboarding_secret_expiry` first.
- **Idempotent bootstrap.** The startup script runs on every boot but exits immediately once the agent reports Connected; its log is at `C:\ProgramData\pawserenity-arc-onboard.log`.
- **RDP exposure kept minimal.** One /32 source, enforced by a validation rule on the variable. The public IP is ephemeral.
- **Not managed by code:** the Windows password, Entra users and their passwords, and `/etc/hosts`.

## Teardown

`terraform destroy`, then delete the VM's device in Entra admin center → Devices (or run `scripts/cleanup-stale.sh`).

## What I'd harden next

- Replace public RDP with SSH access for Arc-enabled servers (RDP tunneled over it) or a GCP IAP tunnel, so no inbound port is open.
- Move the onboarding secret into GCP Secret Manager, readable only by the VM's service account, and delete it after onboarding.
- Use a dedicated GCP service account with no scopes instead of the default compute account.
- Apply Azure Policy and Defender for Servers to the Arc machine, the main payoff of bringing it under Azure management.
