FROM ruby:4.1.0-alpine

ENV APP_ROOT=/usr/src/app
ENV DATABASE_PORT=5432
WORKDIR $APP_ROOT

# * Setup system
# * Install Ruby dependencies
RUN apk add --update \
    build-base \
    netcat-openbsd \
    git \
    postgresql-dev \
    tzdata \
    curl \
    curl-dev \
    libc6-compat \
    musl-dev \
    yaml-dev \
    libffi-dev \
    jemalloc \
 && rm -rf /var/cache/apk/*

ENV LD_PRELOAD=/usr/lib/libjemalloc.so.2
ENV RUBY_YJIT_ENABLE=1 

# Will invalidate cache as soon as the Gemfile changes
COPY Gemfile Gemfile.lock .ruby-version $APP_ROOT/

RUN apk add --no-cache --virtual .commonmarker-build cargo "clang$(clang -dumpversion | cut -d. -f1)-libclang" \
 && bundle config --global frozen 1 \
 && bundle config set without 'test' \
 && bundle install --jobs 2 \
 && apk del .commonmarker-build

# ========================================================
# Application layer

# Copy application code
COPY . $APP_ROOT

RUN bundle exec bootsnap precompile --gemfile app/ lib/

# Precompile assets for a production environment.
# This is done to include assets in production images on Dockerhub.
RUN SECRET_KEY_BASE=1 RAILS_ENV=production bundle exec rake assets:precompile

RUN adduser -D app \
 && mkdir -p tmp/pids log \
 && chown -R app tmp log db/schema.rb
USER app

# Startup
CMD ["bin/docker-start"]
