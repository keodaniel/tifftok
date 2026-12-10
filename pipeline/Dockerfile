# docker build -t podclip .                               # render/plan/select only (small)
# docker build -t podclip:full --build-arg WHISPERX=1 .   # + CPU transcription (large)
# docker run --rm -v "$PWD:/data" -w /data -e ANTHROPIC_API_KEY -e HF_TOKEN podclip:full run session.yaml
FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*
ARG WHISPERX=0
RUN if [ "$WHISPERX" = "1" ]; then \
      pip install --no-cache-dir torch torchaudio --index-url https://download.pytorch.org/whl/cpu && \
      pip install --no-cache-dir whisperx ; fi
WORKDIR /app
COPY pyproject.toml ./
COPY podclip ./podclip
RUN pip install --no-cache-dir .
ENTRYPOINT ["podclip"]
