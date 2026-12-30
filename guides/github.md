# Connect GitHub

After this guide, Qory Apiary lists the open issues of your GitHub repositories, and the
runs of your workspace may open pull requests there. The GitHub adapter, a program that runs
beside Qory Apiary, connects the two.

## What you need

- The latest release of Qory Apiary, with its `compose.yaml` ([Upgrading](upgrading.md)).
- Qory Apiary at an `https` address, started with `docker compose`, and a [reverse
  proxy](install.md#tls-and-the-reverse-proxy) on the same machine. This guide uses
  `https://qory.example.com`.
- The DNS name `github.qory.example.com`, pointing to that machine. The name is always
  `github.` and the host of `PUBLIC_URL`.
- An account in Qory Apiary that is an instance admin and an owner or admin of your
  organisation.
- A workspace made from the card **Software factory** ([Set it
  up](quickstart.md#4-set-it-up)). This guide uses `Main` in the organisation `acme`.
- An account on GitHub that owns the organisation with your repositories.

GitHub sends webhooks to the adapter. If GitHub cannot reach your network, first [set up a
proxy for webhooks](webhook-proxy.md).

## 1. Turn on the adapter

1. In your reverse proxy, send `github.qory.example.com` to `127.0.0.1:8080`, with HTTPS.
   With [Caddy](https://caddyserver.com), the whole `Caddyfile` is:

   ```text
   qory.example.com {
     reverse_proxy 127.0.0.1:4100
   }

   github.qory.example.com {
     reverse_proxy 127.0.0.1:8080
   }
   ```

   If your proxy writes access logs, keep the query strings of `/setup` out of them.
2. In `.env`, set these lines. If you use an external Postgres, leave `postgres,` out:

   ```sh
   COMPOSE_PROFILES=postgres,github
   PUBLIC_URL=https://qory.example.com
   PUBLIC_HOST=qory.example.com
   QORY_INSTALLED_ADAPTERS=github
   QORY_GITHUB_PUBLIC_URL=https://github.qory.example.com
   ```

3. Start the adapter. Qory Apiary restarts too:

   ```sh
   docker compose up -d
   ```

4. In Qory Apiary, open **Instance settings › Adapters**. The list shows **GitHub** with
   **Set up**. If **Set up** is missing, wait a few seconds and reload the page.

## 2. Create the GitHub App

The adapter reads and writes on GitHub as a GitHub App of yours.

1. Sign in to `github.com` as an owner of the organisation, in the same browser.
2. In **Instance settings › Adapters**, select **Set up** beside **GitHub**. The page **Set
   up the GitHub App** opens.
3. In **GitHub organisation (optional)**, enter the organisation that has your
   repositories, such as `acme`. Leave it empty only if the repositories are under your
   GitHub user.
4. Keep **Only the owner (private)** and the **App name**, then select **Continue on
   GitHub**.
5. On GitHub, check the name, change it if it is taken, and select the button that starts
   with **Create GitHub App**. You return to the adapter's page, which shows "The GitHub App
   qory-acme is set up and connected to Qory Apiary: its keys are stored there."
6. Select **Back to Qory Apiary**.

## 3. Choose where work comes from

Work comes into a workspace from its work sources.

1. Open the step **Work sources** of Main's set-up,
   `https://qory.example.com/acme/main/set-up/sources`.
2. Beside **GitHub**, select **Connect**. GitHub opens.
3. On GitHub, select `acme` if GitHub asks where to install the App. Choose all
   repositories or select some, and select **Install**. The first time, GitHub also asks you
   to authorise the App: accept. You return to the step, and the card “GitHub · acme”
   appears.
4. On the card, select **Choose**.
5. Choose **Only selected**, tick the repositories whose issues Main takes in, and select
   **Save**. The card shows the count, such as “3 of 14 repositories”.
6. Select **Continue**. The step **Destinations** opens.

## 4. Choose where changes go

Destinations are the repositories that runs may change.

1. On the card “GitHub · acme”, select **Choose**. The repositories that you chose in **Work
   sources** are ticked. Keep them ticked: if you untick one, its issues leave the Backlog
   too.
2. Tick any other repository that runs may change, and select **Save**. The card shows the
   count.
3. Select **Continue**.

You can change both lists later in **Workspace settings › Work sources** and **Workspace
settings › Destinations**.

## Check that it works

In Main's sidebar, open **Backlog**. The tab **Open** lists the open issues of the
repositories you chose in **Work sources**.

## Next

Runs also need a model and a machine. [Set up Main and run the
test](quickstart.md#8-set-up-main-and-run-the-test): do the steps from **Model** to **Test
run**.
