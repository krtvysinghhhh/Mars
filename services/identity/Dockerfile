FROM node:24-bookworm-slim
WORKDIR /srv/identity
COPY --chown=node:node broker.mjs providers.mjs server.mjs ./
ENV BIND_ADDRESS=0.0.0.0 PORT=3000 MARS_IDENTITY_DB=/tmp/mars-identity.sqlite
USER node
CMD ["node","server.mjs"]
