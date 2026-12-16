# AgWise planting-date/cultivar pipeline: R + DSSAT-CSM + the agwise-data CLI.
# One container run = one usecase config (docker-entrypoint.sh <config>).
#
# Build (local):
#   1. data_sourcing checkout: docker build -t agwise-data:latest .
#   2. Put the DSSAT-CSM v4.8.1.40 tree in ./dssat-bin/v4.8.1.40 (not in git;
#      on Azure it comes from the dssat-bin blob container).
#   3. docker build \
#        --build-arg PIPELINE_COMMIT=$(git rev-parse HEAD) \
#        --build-arg DATASOURCING_COMMIT=$(git -C <data_sourcing> rev-parse HEAD) \
#        --build-arg IMAGE_TAG=<tag> -t agwise-planting-date-and-cultivar:<tag> .
# The three build args only feed the run manifest (code versions).

# --- Stage 1: agwise-data CLI (data_sourcing/Dockerfile) --------------------
FROM agwise-data:latest AS datasourcing

# --- Stage 2: R pipeline -----------------------------------------------------
FROM rocker/geospatial:4.5.2

# main/DSSAT/00_load_packages.R plus packages used elsewhere in main/.
# rocker pins repos to a binary snapshot, so these install prebuilt.
RUN R -e "install.packages(c( \
      'yaml','future','future.apply','furrr','foreach','mgsub', \
      'countrycode','slider','sp','sf','chirps','rlang','scales', \
      'DSSAT','rgl','geodata','tidyverse','terra','tidyterra', \
      'arrow','digest','ggrepel','maps','ncdf4','raster','jsonlite', \
      'rmarkdown','knitr','plotly','crosstalk','leaflet','DT' \
    ))"

# agwise-data's whole /usr/local (Python, site-packages, the CLI). R lives at
# lib/R and bin/R there, so nothing collides.
COPY --from=datasourcing /usr/local /usr/local
COPY --from=datasourcing /opt/agwise-data-src/r/agwise_data.R /opt/agwise-data/r/agwise_data.R

# AGWISE_RAINFALL_SOURCE: agwise-data only auto-detects chirps_v3 from a
# local Landing tree, so set it; otherwise it fetches CHIRPS v2 live.
# CDSAPI_KEY is not set here: pass it at run time.
ENV AGWISE_DATA_BIN=/usr/local/bin/agwise-data \
    AGWISE_DATA_REPO_DIR=/opt/agwise-data \
    AGWISE_DATA_PRODUCTS_DIR=/data/agwise_data/products \
    AGWISE_RAINFALL_SOURCE=chirps_v3 \
    AGWISE_TMPDIR=/tmp/agwise \
    CDSAPI_URL=https://cds.climate.copernicus.eu/api

# DSSAT-CSM binary and support files (genotype files, MODEL.ERR, Data/)
COPY dssat-bin/v4.8.1.40 /opt/DSSAT/v4.8.1.40
# Blob storage drops the executable bit
RUN chmod +x /opt/DSSAT/v4.8.1.40/dscsm048

# blobfuse2 mounts the blob cache and the output container
# (needs --cap-add SYS_ADMIN --security-opt apparmor:unconfined --device /dev/fuse)
RUN apt-get update && apt-get install -y --no-install-recommends \
      curl gnupg fuse3 \
    && curl -sSL -O https://packages.microsoft.com/config/ubuntu/24.04/packages-microsoft-prod.deb \
    && dpkg -i packages-microsoft-prod.deb \
    && rm packages-microsoft-prod.deb \
    && apt-get update && apt-get install -y --no-install-recommends blobfuse2 \
    && rm -rf /var/lib/apt/lists/*

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

# Pipeline code and DSSAT templates only (no local data, logs or secrets)
COPY main /workspace/main
COPY usecases /workspace/usecases
COPY Landing /workspace/Landing
WORKDIR /workspace

# dscsm048 reads cultivars from its own Genotype/ folder, so append this
# repo's custom cultivar/ecotype/species entries there.
RUN for f in Landing/DSSAT/*.CUL Landing/DSSAT/*.ECO Landing/DSSAT/*.SPE; do \
      base=$(basename "$f"); \
      target="/opt/DSSAT/v4.8.1.40/Genotype/${base}"; \
      [ -f "$target" ] && grep -v '^[!*@]' "$f" | grep -v '^[[:space:]]*$' >> "$target"; \
    done

ARG PIPELINE_COMMIT=unknown
ARG DATASOURCING_COMMIT=unknown
ARG IMAGE_TAG=unknown
ENV PIPELINE_COMMIT=$PIPELINE_COMMIT \
    DATASOURCING_COMMIT=$DATASOURCING_COMMIT \
    IMAGE_TAG=$IMAGE_TAG

ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["usecases/configs/RWA/maize_sep_init.yml"]
