# Use a slim Node.js base image, which gives us `npm`.
FROM node:20-slim AS base

# Set non-interactive frontend to avoid prompts during package installation.
ENV DEBIAN_FRONTEND=noninteractive

# Install base tools and GPG support for external package repositories.
RUN apt-get update && apt-get install -y \
  curl gpg git gosu ca-certificates expect apt-transport-https python3 \
  && rm -rf /var/lib/apt/lists/*

# Add certificates
COPY certs/ /usr/local/share/ca-certificates/
RUN update-ca-certificates

ARG CONTAINER_VARIANT=base
RUN case "$CONTAINER_VARIANT" in \
      base|kerberos|dotnet|kerberos-dotnet) ;; \
      *) echo "Invalid CONTAINER_VARIANT: $CONTAINER_VARIANT (expected base, kerberos, dotnet, or kerberos-dotnet)." >&2; exit 1 ;; \
    esac

RUN case "$CONTAINER_VARIANT" in \
      kerberos|kerberos-dotnet) apt-get update && apt-get install -y --no-install-recommends \
        krb5-user libgssapi-krb5-2 \
        && rm -rf /var/lib/apt/lists/* ;; \
    esac

RUN case "$CONTAINER_VARIANT" in \
      dotnet|kerberos-dotnet) \
        mkdir -p /etc/apt/keyrings \
        && curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor -o /etc/apt/keyrings/microsoft.gpg \
        && chmod go+r /etc/apt/keyrings/microsoft.gpg \
        && . /etc/os-release \
        && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/microsoft.gpg] https://packages.microsoft.com/debian/${VERSION_ID}/prod ${VERSION_CODENAME} main" > /etc/apt/sources.list.d/microsoft-prod.list \
        && apt-get update && apt-get install -y dotnet-sdk-10.0 \
        && rm -rf /var/lib/apt/lists/* ;; \
    esac

# ARG for the Copilot CLI version - passed from build process
# This ensures cache invalidation when a new version is available
ARG COPILOT_VERSION=latest

# Install the standalone GitHub Copilot CLI via npm.
RUN npm config set cafile /etc/ssl/certs/ca-certificates.crt
RUN npm install -g @github/copilot@${COPILOT_VERSION}

# Set the working directory for the container.
WORKDIR /workspace

# Configure Git with a default user name and email to avoid warnings when using the Copilot CLI.
RUN git config --system user.name "Copilot" \
    && git config --system user.email "copilot@local.invalid"

# Normalize line endings and guarantee the executable entrypoint path.
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh \
  && chmod 0755 /usr/local/bin/entrypoint.sh

# Label for image cleanup
LABEL project="copilot"

# The entrypoint script will handle user creation and command execution.
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

# The default command to run if none is provided.
CMD [ "copilot", "--banner" ]

# A build without variants remains lightweight.
FROM base AS default
