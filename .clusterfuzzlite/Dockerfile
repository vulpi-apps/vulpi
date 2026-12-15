FROM gcr.io/oss-fuzz-base/base-builder:v1@sha256:5c9ca0aedf9137c79c36219a47904393c3a0dcfd9ac3ae0d6cefd47a69ce482b
COPY . $SRC/vulpi
WORKDIR $SRC/vulpi
COPY ./.clusterfuzzlite/build.sh $SRC/
