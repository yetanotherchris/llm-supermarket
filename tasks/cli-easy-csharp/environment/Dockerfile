FROM mcr.microsoft.com/dotnet/sdk:10.0

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    python3 \
    python3-pytest \
    && rm -rf /var/lib/apt/lists/*

COPY README.md /app/README.md
COPY kr9tu4e1da4u3nifdd99g9tf5o /app/kr9tu4e1da4u3nifdd99g9tf5o
COPY Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY /app/Iyxcijgc9bp3o5Y0npW6xqUvwWNcc3MA4SadB0sR6cY

RUN git init \
    && git config user.email "benchmark@llm-supermarket.local" \
    && git config user.name "llm-supermarket" \
    && git add . \
    && git commit -m "Initial commit"
