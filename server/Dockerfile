# Build from the repo root: docker build -f server/Dockerfile .
FROM python:3.12-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg fonts-dejavu-core git ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*

# CPU-only PyTorch first so whisperx doesn't pull the CUDA build.
RUN pip install --no-cache-dir torch torchaudio --index-url https://download.pytorch.org/whl/cpu \
 && pip install --no-cache-dir whisperx \
 && pip install --no-cache-dir silero-vad onnxruntime

# YuNet face detector for the speaker setup (podclip falls back to Haar cascades without it).
RUN mkdir -p /opt/models \
 && curl -fsSL -o /opt/models/face_detection_yunet_2023mar.onnx \
    https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx \
 && echo "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4  /opt/models/face_detection_yunet_2023mar.onnx" | sha256sum -c -

COPY pipeline /src/pipeline
COPY server /src/server
# The faces extra brings opencv-python-headless + numpy (wheels bundle what they need; no extra apt libs).
RUN pip install --no-cache-dir "/src/pipeline[faces]" /src/server

ENV DATA_DIR=/data PYTHONUNBUFFERED=1 PODCLIP_YUNET=/opt/models/face_detection_yunet_2023mar.onnx
VOLUME /data
CMD ["python", "-m", "clipworker.worker"]
