# Signing in to a connected application

A connected application is another application that people open with their Qory Apiary
account. It signs them in by OpenID Connect: the authorization code flow with PKCE, where
Qory Apiary is the provider and the application the client. This page has what a client
needs beyond the standard. An ordinary client library speaks it: the tests sign in with one.

The code is in `lib/apiary/connected_applications/` and
`lib/apiary_web/controllers/oauth_controller.ex`.

## What each side knows of the other

An instance admin connects an application once, for the whole instance. The application is
open to the people of every organisation; who may use it, it decides by itself.

| Qory Apiary has | |
|---|---|
| name | what people see |
| address | an `https` address without a query or a fragment, at most 255 characters. It is the application's `client_id`. |
| return address | the `redirect_uri`, an `https` address without a fragment, at most 255 characters |
| public key | a P-256 key as a JWK with `kty`, `crv`, `x` and `y` |

The application has the instance's address, which is the issuer, and the private half of its
key. A JWK with `d`, the private half, is refused.

**The address is the `client_id`, compared character by character.** Qory Apiary keeps it
without a slash at the end, also when it was entered with one. The application uses the same
text: `https://books.example.com`, not `https://books.example.com/`.

**When the application's address changes,** both sides change it: the instance admin in Qory
Apiary, and the application in its own settings. Every sign-in under the old address ends,
and people sign in again once. A changed name or key ends no sign-in.

## The addresses

| Address | |
|---|---|
| `GET /.well-known/openid-configuration` | what the instance supports; may be kept for 5 minutes |
| `GET /oauth/keys` | the public keys that check an ID token, each with its `kid`; may be kept for 5 minutes |
| `GET /oauth/authorize` | where the application sends the person's browser |
| `POST /oauth/token` | where the application gets its tokens |
| `POST /oauth/revoke` | where the application logs a person out |

While no application is connected, each of them is `404`. An application reads the keys as a
list, and reads it again when a token has a `kid` it does not know.

## Sending a person to sign in

`GET /oauth/authorize` takes:

| Parameter | |
|---|---|
| `client_id` | the application's address |
| `redirect_uri` | the return address, exactly as it is stored |
| `response_type` | `code` |
| `scope` | `openid`, and `email` and `organisations` as needed; any other is ignored |
| `state`, `nonce` | both required, 1 to 512 printable ASCII characters each |
| `code_challenge`, `code_challenge_method` | required, with the method `S256` |

The path and the query together are at most 2,048 bytes, encoded as they are sent.

A person who is signed in to Qory Apiary goes straight back. Anyone else logs in first. They
come to the return address with `code` and `state`.

An unknown `client_id` or another `redirect_uri` is answered "Not Found", and the person is
sent nowhere. Every other mistake goes back to the return address with `state` and `error`:

| `error` | |
|---|---|
| `unsupported_response_type` | `response_type` is not `code` |
| `invalid_scope` | `scope` has no `openid` |
| `invalid_request` | `state`, `nonce` or the code challenge is missing or not as above, or the address is too long |

`prompt` and `max_age` are not supported and are ignored: with `prompt=none`, a person who is
signed out sees the log-in page.

The person comes back by a page that loads the return address, not by a redirect, and with
no referrer.

## Getting the tokens

`POST /oauth/token` takes a form. The application proves itself in each request with
`private_key_jwt`: `client_assertion_type` is
`urn:ietf:params:oauth:client-assertion-type:jwt-bearer`, and `client_assertion` is a JWT
signed with the application's key, with ES256, and these claims:

| Claim | |
|---|---|
| `iss`, `sub` | the application's address |
| `aud` | the issuer, as text or as a list of one |
| `exp` | not past, and at most 5 minutes ahead |
| `iat`, `nbf` | may be left out; not ahead |
| `jti` | new for each request, at most 255 bytes |

The clocks may differ by 60 seconds. An assertion works once.

With `grant_type=authorization_code`, the request has `code`, `redirect_uri` and
`code_verifier`. A code lives 60 seconds and works once. A refused code is spent, and a code
used again ends the sign-in it made.

With `grant_type=refresh_token`, the request has `refresh_token`.

The answer is JSON:

| Field | |
|---|---|
| `id_token` | what the application reads of the person, below |
| `refresh_token` | the next refresh token. **Where an answer has none, the application keeps the one it has.** |
| `scope` | the scopes given |
| `token_type`, `expires_in` | `Bearer` and `300` |
| `access_token` | there because the standard asks for it: it opens nothing |

An error is `{"error": "…"}`:

| Status | `error` | |
|---|---|---|
| 400 | `invalid_grant` | the code or the refresh token is not taken: the person signs in again |
| 400 | `invalid_request`, `unsupported_grant_type` | the request is not as above |
| 401 | `invalid_client` | the application did not prove itself; the server's log says why |
| 429 | `temporarily_unavailable` | too many requests whose proof failed; `Retry-After` has the seconds to wait |

## The ID token

A JWT signed with RS256, valid for 5 minutes:

```json
{"iss": "https://qory.example.com",
 "sub": "0b5e8a52-6c1d-4f0e-9a53-3f1f2c7d9e10",
 "aud": "https://books.example.com",
 "iat": 1798650000, "exp": 1798650300,
 "nonce": "the nonce of the request",
 "email": "dana@example.com", "email_verified": true,
 "organisations": [
   {"id": "7c0f3f7f-2b64-4c55-8c1b-6a0d1e2f3a4b", "slug": "acme", "name": "Acme",
    "level": "owner", "url": "https://qory.example.com/acme"}]}
```

- `sub` is the person's id and never changes. The email address may.
- `nonce` is in the first token of a sign-in alone.
- `email` and `email_verified` come with the scope `email`.
- `organisations` comes with the scope `organisations`: every organisation the person is a
  member of, with their level there, the one they used last first. The list leaves out
  suspended memberships, and organisations that are suspended or marked for deletion. An
  organisation that is not in the list gives no access now; the application keeps its data,
  as the organisation can come back. `id` never changes; `slug`, `name` and `url`, the
  organisation's page in Qory Apiary, may.
- The token has no size limit: with many organisations it is over the 4 KB that a cookie
  holds, so the application keeps it on its server.

## Staying signed in

The application refreshes when the ID token is over, so what it knows of a person is at most
5 minutes old. Each refresh gives the next refresh token and ends the one before it.

Two requests of the application may refresh at once. The token that was just replaced is
taken for 30 more seconds, and answers with an ID token and no refresh token. Later, or with
an older token, the sign-in ends.

A refresh is refused with `invalid_grant` once

- the person logged out of Qory Apiary, or a connected application logged them out, in the
  browser they signed in with, or their session there is over;
- they changed their password, or their account was suspended or deleted;
- the application's address changed.

The application then sends the person to sign in again. Someone who is still signed in to
Qory Apiary comes back with no page to fill in.

An application that an instance admin removed gets `401` with `invalid_client`, or `404` at
every address when no other is connected. It then signs its people out.

## Logging a person out

**`POST /oauth/revoke` ends the person's session in Qory Apiary,** in the browser they signed
in with, and with it their sign-in to every connected application. An application calls it
for "Log out" only.

It takes a form with `token`, the refresh token, and the application's proof, as
`/oauth/token` does. The refresh token before the newest is taken too, without the limit of
30 seconds. `token_type_hint` is ignored.

The answer is `200` without content, also when nothing ended: for a token that is over,
unknown, older or another application's. A request without `token` gets `400` with
`invalid_request`. A failed proof is answered as at `/oauth/token`.

## Opening the application from Qory Apiary

Qory Apiary opens the application's address with `?organisation=<id>`, the id of the
organisation the person came from. It only says which organisation to show. The application
looks the id up in the person's `organisations` and ignores one that is not there.
