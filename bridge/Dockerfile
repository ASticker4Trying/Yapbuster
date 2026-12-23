FROM node:20-alpine
WORKDIR /app
COPY server.js ./
COPY public ./public
VOLUME ["/app/data"]
EXPOSE 5032
CMD ["node", "server.js"]
