FROM nginx:1.27.5-alpine

# Numéro de groupe affiché sur la page (valeur transmise par compose.yaml / .env)
ARG GROUPE=XX

LABEL org.opencontainers.image.title="portail-campus" \
      org.opencontainers.image.description="Portail du campus (INGE4 SRT) - Nginx + page HTML" \
      org.opencontainers.image.version="1.0"

# Configuration du serveur web et page du portail, embarquées dans l'image
COPY default.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html
RUN sed -i "s/__GROUPE__/${GROUPE}/g" /usr/share/nginx/html/index.html

EXPOSE 80

# Le conteneur est "healthy" quand le serveur répond sur le port 80
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -q --spider http://127.0.0.1/ || exit 1
