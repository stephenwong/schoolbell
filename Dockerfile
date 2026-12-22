# syntax=docker/dockerfile:1

# --- Build Stage ---
FROM ruby:4.0.10-slim@sha256:eaecebca63205af55a09292294e4d2421c20b07ae5ee7192ae6a9c3f7aff07f5 AS builder

WORKDIR /app

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential \
    git \
    libyaml-dev \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

COPY Gemfile Gemfile.lock .ruby-version ./

RUN bundle config --global frozen 1 \
    && bundle config --global without "development test" \
    && bundle install --jobs 4 --retry 3 \
    && rm -rf /usr/local/bundle/cache/*.gem \
    && find /usr/local/bundle/gems/ -name "*.c" -delete \
    && find /usr/local/bundle/gems/ -name "*.o" -delete \
    && find /usr/local/bundle/gems/ -iname "*.jar" -delete

# --- Runtime Stage ---
FROM ruby:4.0.10-slim@sha256:eaecebca63205af55a09292294e4d2421c20b07ae5ee7192ae6a9c3f7aff07f5 AS runtime

WORKDIR /app

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    ca-certificates \
    tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 appuser \
    && useradd --uid 10001 --gid 10001 --create-home --shell /usr/sbin/nologin appuser

COPY --from=builder /usr/local/bundle /usr/local/bundle
COPY --chown=root:root . .

ENV RACK_ENV=production \
    PORT=8080 \
    BUNDLE_WITHOUT="development:test"

ENV BOOTSNAP_APP_ROOT=/app \
    BOOTSNAP_CACHE_DIR=/app/tmp/cache

RUN bundle exec bootsnap precompile --gemfile lib/ config/ app.rb

USER appuser

EXPOSE 8080

CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]
