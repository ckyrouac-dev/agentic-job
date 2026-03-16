ARG BASE_IMAGE=docker.io/library/node:20-slim
FROM ${BASE_IMAGE}

RUN npm install -g @anthropic-ai/claude-code

WORKDIR /workspace

RUN mkdir -p /root/.claude

ENTRYPOINT ["claude"]
