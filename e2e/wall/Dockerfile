# The wall's image of the end to end job, built by run.sh: a Debian with curl, for the
# session, and git and sh, for the git session qory runs in the image after the agent of
# a run that may write, and the session's program at /usr/local/bin/fake-runtime. Its user
# is the wall user, 1000:1000, the uid qory runs as on the node. The base is CI's copy of
# Debian, pinned by its digest.
FROM ghcr.io/qoryai/ci-images:debian-trixie-20260918-slim@sha256:a99cfc517144bc59b1978475ec53b46ecabec7e43635402ee5b77cc54cd1b20a
RUN apt-get update \
  && apt-get install --yes --no-install-recommends ca-certificates curl git \
  && rm -rf /var/lib/apt/lists/*
COPY fake-runtime /usr/local/bin/fake-runtime
RUN chmod 755 /usr/local/bin/fake-runtime
USER 1000:1000
