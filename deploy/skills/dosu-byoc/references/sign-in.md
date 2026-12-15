# Sign-in for a Dosu deployment

Choose one identity provider trusted to assert work email addresses. Use
the agreed hostname for `DOMAIN`. Assign the first admin and intended
users or groups. Follow only the selected protocol.

## Changing providers on an existing installation

**Before applying a change to SAML or replacing a SAML provider**, confirm
the impact with the customer. Users get new user IDs. A matching email
carries over the organization role only. Private sessions stay with the old
user ID and may become inaccessible to the new account. Confirm the admin
is assigned to the new application and agree on how to handle
private history before proceeding.

## Preflight

Include `--workspace-domains` only for Google Workspace. On EKS or GKE
with another provider, use `--sign-in-host HOST` instead. Supply only the
hostname of the SAML metadata URL or OIDC issuer (the Okta domain or
`login.microsoftonline.com` for Entra OIDC). The sign-in job and auth
service need HTTPS access to the provider. Allow these destinations for
the selected protocol. Update the application URLs after a hostname change.

- Google Workspace uses `accounts.google.com`, `oauth2.googleapis.com` and
  `www.googleapis.com`.
- OIDC uses the endpoints listed in `ISSUER/.well-known/openid-configuration`.
  The cluster preflight probes only the selected host.
- SAML uses the identity provider's metadata URL.

## SAML 2.0

For AWS IAM Identity Center, [add a customer-managed SAML application](https://docs.aws.amazon.com/singlesignon/latest/userguide/customermanagedapps-set-up-your-own-app-saml2.html).
For another SAML provider, create the equivalent application.

| Application setting | Value |
| --- | --- |
| ACS URL | `https://DOMAIN/auth/v1/sso/saml/acs` |
| Audience (entity ID) | `https://DOMAIN/auth/v1/sso/saml/metadata` |
| Attribute `email` | Work email. In IAM Identity Center map `${user:email}` with format `unspecified`. |
| Optional start URL | `https://DOMAIN/auth/sign-in` |

Get the **identity provider's HTTPS metadata URL** from its admin console.
The audience URL above identifies Dosu. Send the following H4.

```text
H4: sign-in for Dosu
Provider: SAML (include provider name)
Identity provider metadata URL:
Sign-in button label:
```

Leave both OAuth client secrets empty. The init job generates the SAML
signing key. Use `ADX_SIGN_IN=saml` for the secret check below.

## Google Workspace or OpenID Connect (OIDC)

Create a web application with the exact redirect URI
`https://DOMAIN/auth/v1/callback`. Keep the client secret with the
operator for the secret step in the runtime guide.

| Provider | Setup | Additional H4 details |
| --- | --- | --- |
| Google Workspace | In Google Auth Platform choose Internal, then a Web application client. | Google Cloud project |
| Okta | Create an OIDC Web Application and assign it to the intended users. | Okta domain |
| Microsoft Entra | Register a single-tenant app with a Web redirect URI. Create a client secret and save its **Value**. Confirm each user has an email address. | Directory (tenant) ID |
| Other OIDC | Include the `email` claim in ID tokens. Discovery must be reachable over public HTTPS. | HTTPS issuer URL and sign-in button label |

```text
H4: sign-in for Dosu
Provider:
Client ID:
Additional details from the table:
Redirect URI: https://DOMAIN/auth/v1/callback
```

## Secret check

The operator enters the selected client secret directly in AWS Secrets
Manager or Google Secret Manager. For Google Workspace use
`dosu-google-client-secret`, for OIDC use `dosu-oidc-client-secret`, and
for SAML skip both. Use the installation's own prefix if it differs.

Use `ADX_SIGN_IN=""` for Google or OIDC and `ADX_SIGN_IN=saml` for SAML
on the runtime guide's AWS `after` or Google Cloud `secrets` command.
Independently, set `ADX_MODEL_KEYS=""` for dashboard model setup on a new
installation. For deployment-managed keys use the agreed variable names,
never key values. Preserve existing settings on upgrades.
