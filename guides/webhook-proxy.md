# Receive webhooks through a proxy

When something changes in a system that an adapter connects to, such as GitHub, the system
sends a webhook, an HTTPS request, to the adapter. Use this guide if your adapters are in a
private network and that system cannot reach them.

You need a proxy with a public address. Qory Apiary does not include one. This guide uses
[frp](https://github.com/fatedier/frp); any proxy that forwards a request by its path, with
the path and the body unchanged, works the same way.

## One address, a path for each adapter

All adapters share one public address, and each adapter has a path under it. The guide uses
two adapters: GitHub, and a help desk that stands for any other.

| Public address | Goes to |
|---|---|
| `https://hooks.example.com/webhooks/github` | the GitHub adapter, `127.0.0.1:8080` |
| `https://hooks.example.com/webhooks/helpdesk` | the help desk adapter, `127.0.0.1:8090` |
| any other path | nothing: `404` |

Only these paths are public. The adapter's address in `QORY_GITHUB_PUBLIC_URL` stays in your
network: browsers and Qory Apiary use it, and it still needs HTTPS there. If a private
certificate authority signed its certificate, set
[`SSL_CERT_FILE`](install.md#adapter-calls).

## Set the address

1. In `.env`, set the public address, with no path and no slash at the end:

   ```sh
   WEBHOOK_URL=https://hooks.example.com
   ```

2. Run `docker compose up -d`.

`compose.yaml` gives the GitHub adapter the address followed by `/webhooks/github`. For
another adapter, add the same line to the `environment` of its service, with the adapter's
name:

```yaml
QORY_HELPDESK_WEBHOOK_URL: ${WEBHOOK_URL:+${WEBHOOK_URL}/webhooks/helpdesk}
```

## Set up the proxy

You need a server with a public address, the name `hooks.example.com` pointing to it, and
its ports 80, 443 and 7000 open. On that server, [Caddy](https://caddyserver.com) gets the
certificate and receives HTTPS, and `frps`, frp's server, forwards each path. `frpc`, frp's
client, runs on the machine of the adapters and connects to `frps`.

1. On the server, write `Caddyfile`:

   ```text
   hooks.example.com {
     reverse_proxy 127.0.0.1:8080
   }
   ```

2. On the server, write `frps.toml`. Make the token with `openssl rand -hex 32`:

   ```toml
   bindPort = 7000
   proxyBindAddr = "127.0.0.1"
   vhostHTTPPort = 8080
   auth.token = "<a long secret>"
   ```

3. On the machine of the adapters, write `frpc.toml`, with one `[[proxies]]` block for each
   adapter. `localPort` is the adapter's port on that machine: for GitHub,
   `QORY_GITHUB_HOST_PORT` in `.env`, or 8080 if you did not set it.

   ```toml
   serverAddr = "hooks.example.com"
   serverPort = 7000
   auth.token = "<the same secret>"

   [[proxies]]
   name = "github"
   type = "http"
   localPort = 8080
   customDomains = ["hooks.example.com"]
   locations = ["/webhooks/github"]

   [[proxies]]
   name = "helpdesk"
   type = "http"
   localPort = 8090
   customDomains = ["hooks.example.com"]
   locations = ["/webhooks/helpdesk"]
   ```

4. Start `caddy run` and `frps -c frps.toml` on the server, and `frpc -c frpc.toml` on the
   machine of the adapters. Run all three as services, so that they start again after a
   restart of the machine.

To add an adapter later, add its block to `frpc.toml` and restart `frpc`. The server does not
change.

## Give GitHub the address

- **A new GitHub App** gets the address when you press **Set up** on the adapter's page
  under **Instance settings › Adapters**. Set `WEBHOOK_URL` first.
- **A GitHub App that exists** keeps its address until you change it. On GitHub, open the
  App's settings, set **Webhook URL** to `https://hooks.example.com/webhooks/github`, and
  tick **Active** if it is off.

## Check that it works

1. Send an empty request:

   ```sh
   curl -i -X POST https://hooks.example.com/webhooks/github
   ```

   `400` means that the request reached the adapter. `404` means that the path or
   `localPort` is wrong, or that `frpc` or the adapter is not running. `503` means that the
   adapter is still starting, or that its GitHub App is not set up.
2. On GitHub, open the App's settings, then **Advanced › Recent Deliveries**. A webhook that
   the adapter received shows `202`.

## When the proxy is down

GitHub does not send a failed webhook again. When the proxy is back, you can resend those of
the past 3 days by hand, under **Advanced › Recent Deliveries**.

The GitHub adapter also reads GitHub every hour, unless you change that on the adapter's page
under **Instance settings › Adapters**. It then finds the issues, comments, repositories and
open pull requests that changed. It does not find a comment that was deleted, or a state that
came and went between two reads.
