FROM nginx:1.30.3-alpine

LABEL project="rheinblick-docker-servicebetrieb" \
      component="reverse-proxy" \
      maintainer="rheinblick-it"

RUN rm -f /etc/nginx/conf.d/default.conf

COPY nginx.conf /etc/nginx/nginx.conf
COPY conf.d/portal.conf /etc/nginx/conf.d/portal.conf

