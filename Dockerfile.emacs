# Pinned Emacs release; the previous master-* tag pulled a new Emacs snapshot
# (and GnuTLS) on every rebuild. 31.x is required: current MELPA transient
# (pulled in by gptel/org-roam) conflicts with the transient bundled in 30.x.
FROM silex/emacs:31.1-alpine-ci-eask

# Cron stuff
RUN mkfifo -m 0666 /var/log/cron.log

# Install uv
COPY --from=ghcr.io/astral-sh/uv:0.10.9 /uv /uvx /bin/

# Install trafilatura
RUN uv tool install -q "trafilatura>=2.0.0,<3.0.0" && uv cache clean -q

# Install sem-arxiv (arXiv paper fetcher used by sem-arxiv.el)
COPY app/python/sem-arxiv/pyproject.toml /opt/sem-arxiv/pyproject.toml
COPY app/python/sem-arxiv/src /opt/sem-arxiv/src
RUN uv tool install -q /opt/sem-arxiv && uv cache clean -q \
    && "$(uv tool dir --bin)/sem-arxiv" --help >/dev/null

# Install watchdog/runtime timezone dependencies
RUN apk add --no-cache util-linux tzdata

# orgnote-cli syncs /data/org-roam with the self-hosted orgnote server
RUN apk add --no-cache nodejs npm \
    && npm install -g --ignore-scripts --no-fund --no-audit orgnote-cli@0.64.0 \
    && npm cache clean --force

# Create app directory
WORKDIR /app

# Copy elisp source files
COPY app/elisp/ /app/elisp/

# Copy Eask manifest
COPY Eask /app/Eask
COPY sem-assistant.el /app/sem-assistant.el

# Copy crontab
COPY crontab /etc/cron.d/sem-cron

# Set permissions for crontab
RUN chmod 0744 /etc/cron.d/sem-cron

# Copy start-cron wrapper script
COPY dev/start-cron /usr/local/bin/start-cron
COPY dev/sem-daemon-watchdog /usr/local/bin/sem-daemon-watchdog
RUN chmod +x /usr/local/bin/start-cron \
    && chmod +x /usr/local/bin/sem-daemon-watchdog \
    && touch /var/log/cron.log \
    && mkdir -p /data/tasks /data/org-roam/digest /data/org-roam/journal /data/elfeed \
    && git config --global --add safe.directory /data/org-roam \
    && git config --global user.name "SemyonSinchenko" \
    && git config --global user.email "ssinchenko@apache.org"

# Install packages at build time - build fails if any package fails
RUN eask install

# Set entrypoint to start cron and emacs in daemon mode
CMD ["/usr/local/bin/start-cron"]
