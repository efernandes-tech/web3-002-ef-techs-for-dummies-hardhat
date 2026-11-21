# Dockerfile for CapRover deployment
FROM node:20-alpine

# Set working directory
WORKDIR /app

# Copy package files
COPY package*.json ./

# Install dependencies
RUN npm ci

# Copy source code
COPY . .

# Rebuild .env.production from the VITE_ENV_FILE_B64 build-arg
# (set by support/deploy.sh; the .dockerignore excludes .env.* files).
# Vite inlines VITE_* vars at build time.
ARG VITE_ENV_FILE_B64=""
RUN if [ -n "$VITE_ENV_FILE_B64" ]; then \
        printf '%s' "$VITE_ENV_FILE_B64" | base64 -d > .env.production; \
    fi

# Build the app (Vite will automatically use .env.production)
RUN npm run build

# Install serve to serve static files
RUN npm install -g serve

# Expose port (CapRover uses PORT environment variable)
EXPOSE 3000

# Let Docker Swarm replace the container when the server stops responding
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:3000/ || exit 1

# Start the app
CMD ["serve", "-s", "dist", "-l", "3000"]
