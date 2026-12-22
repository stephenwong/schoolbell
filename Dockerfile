# syntax=docker/dockerfile:1

# --- Build Stage ---
FROM ruby:4-slim AS builder

WORKDIR /app

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential \
    git \
    libyaml-dev \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

COPY Gemfile ./

RUN bundle config --global without "development test" \
    && bundle install --jobs 4 --retry 3 \
    && rm -rf /usr/local/bundle/cache/*.gem \
    && find /usr/local/bundle/gems/ -name "*.c" -delete \
    && find /usr/local/bundle/gems/ -name "*.o" -delete \
    && find /usr/local/bundle/gems/ -iname "*.jar" -delete

# --- Runtime Stage ---
FROM ruby:4-slim AS runtime

WORKDIR /app

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    ca-certificates \
    tzdata \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 appuser \
    && useradd --uid 10001 --gid 10001 --create-home --shell /usr/sbin/nologin appuser

COPY --from=builder /usr/local/bundle /usr/local/bundle
COPY --from=builder /app/Gemfile.lock ./Gemfile.lock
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
