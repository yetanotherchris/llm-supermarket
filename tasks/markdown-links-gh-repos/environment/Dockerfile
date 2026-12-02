FROM python:3.12-slim

WORKDIR /app

RUN pip install --no-cache-dir pytest

COPY README.md /app/README.md
COPY repos.json /app/repos.json
