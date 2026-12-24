# syntax=docker/dockerfile:1
# check=error=true

# This Dockerfile is designed for production, not development. The app expects an HTTPS proxy in front of it.
# docker build -t remedium .
# docker run -d -p 3000:3000 -v remedium-storage:/rails/storage -e APP_DOMAIN=<host> -e SECRET_KEY_BASE=<bin/rails secret> -e TELEGRAM_WEBHOOK_SECRET=<random string> --name remedium remedium
# /rails/storage holds the databases and the photos. All variables: README.md, "Environment Variables".

# For a containerized dev environment, see Dev Containers: https://guides.rubyonrails.org/getting_started_with_devcontainer.html

# Make sure RUBY_VERSION matches the Ruby version in .ruby-version
ARG RUBY_VERSION=4.0.10
# Make sure GO_VERSION matches the Go version in cli/go.mod
ARG GO_VERSION=1.27

# Builds the `remedium` CLI for every platform the app offers for download. Go
# cross-compiles, so this runs on the machine that builds, whatever the image is for.
FROM --platform=$BUILDPLATFORM docker.io/library/golang:$GO_VERSION-alpine AS cli
WORKDIR /src
COPY bin/build-cli bin/
COPY cli cli
RUN bin/build-cli --release /release

FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

# Rails app lives here
WORKDIR /rails

# Install base packages
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y curl libjemalloc2 libvips sqlite3 && \
    ln -s /usr/lib/$(uname -m)-linux-gnu/libjemalloc.so.2 /usr/local/lib/libjemalloc.so && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Set production environment variables and enable jemalloc for reduced memory usage and latency.
ENV RAILS_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development:test" \
    LD_PRELOAD="/usr/local/lib/libjemalloc.so"

# Throw-away build stage to reduce size of final image
FROM base AS build

# Install packages needed to build gems
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git libvips libyaml-dev libssl-dev pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Install application gems
COPY .ruby-version Gemfile Gemfile.lock ./

# Install the Bundler version named on the last line of Gemfile.lock. If `bundle install` does it,
# a failed download is only a warning, and every Ruby process has to restart to switch versions.
RUN gem install bundler --version "$(tail -n 1 Gemfile.lock)" && \
    bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/cache "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    # -j 1 disable parallel compilation to avoid a QEMU bug: https://github.com/rails/bootsnap/issues/495
    bundle exec bootsnap precompile -j 1 --gemfile

# Copy application code. Without the CLI, or a change to it would repeat the steps below.
COPY --exclude=cli --exclude=bin/build-cli . .

# Precompile bootsnap code for faster boot times.
# -j 1 disable parallel compilation to avoid a QEMU bug: https://github.com/rails/bootsnap/issues/495
RUN bundle exec bootsnap precompile -j 1 app/ lib/

# Precompiling assets for production without requiring secret RAILS_MASTER_KEY
RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile




# Final stage for app image
FROM base

# Run and own only the runtime files as a non-root user for security
RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /bin/bash
# Copy built artifacts: gems, application
COPY --chown=rails:rails --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --chown=rails:rails --from=build /rails /rails
COPY --from=cli /release /rails/public/cli

RUN mkdir -p /rails/storage && chown -R rails:rails /rails/storage

USER 1000:1000

# Entrypoint prepares the database.
ENTRYPOINT ["/rails/bin/docker-entrypoint"]

# Start the server by default, this can be overwritten at runtime
EXPOSE 3000
ENV SOLID_QUEUE_IN_PUMA="true"
CMD ["./bin/rails", "server", "-b", "0.0.0.0"]
