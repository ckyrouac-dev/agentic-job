ARG BASE_IMAGE=docker.io/library/node:20-slim
FROM ${BASE_IMAGE}

RUN npm install -g @anthropic-ai/claude-code

RUN useradd -m -s /bin/bash claude
WORKDIR /workspace
RUN chown claude:claude /workspace

USER claude

CMD ["sleep", "infinity"]
