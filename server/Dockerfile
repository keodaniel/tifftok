# Build from the repo root: docker build -f server/Dockerfile .
FROM python:3.12-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg fonts-dejavu-core git \
 && rm -rf /var/lib/apt/lists/*

# CPU-only PyTorch first so whisperx doesn't pull the CUDA build.
RUN pip install --no-cache-dir torch torchaudio --index-url https://download.pytorch.org/whl/cpu \
 && pip install --no-cache-dir whisperx

COPY pipeline /src/pipeline
COPY server /src/server
RUN pip install --no-cache-dir /src/pipeline /src/server

ENV DATA_DIR=/data PYTHONUNBUFFERED=1
VOLUME /data
CMD ["python", "-m", "tankclip.worker"]
