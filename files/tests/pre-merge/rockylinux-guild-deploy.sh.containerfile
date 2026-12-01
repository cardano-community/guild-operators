FROM --platform=$BUILDPLATFORM rockylinux/rockylinux:9
ARG G_ACCOUNT
ARG COMMIT
ARG BRANCH
ARG CNODE_HOME=/opt/cardano/cnode

ENV \
  LANG=C.UTF-8 \
  USER=root \
  PATH=$CNODE_HOME/bin:$CNODE_HOME/scripts:/root/.local/bin:/root/.ghcup/bin:$PATH \
  G_ACCOUNT=$G_ACCOUNT \
  BRANCH=$BRANCH \
  COMMIT=$COMMIT

WORKDIR /

# The optional github_token build secret lifts GitHub's API limit for the
# deploy's release lookups. A secret mount is never stored in the image.
RUN --mount=type=secret,id=github_token \
    dnf -y --allowerasing install findutils git jq &&\
    dnf clean all &&\
    mkdir -pv /root/.local/bin /root/.ghcup/bin &&\
    curl -s -f -k -o guild-deploy.sh "https://raw.githubusercontent.com/${G_ACCOUNT}/guild-operators/${BRANCH}/scripts/cnode-helper-scripts/guild-deploy.sh" &&\
    chmod 755 guild-deploy.sh &&\
    export SUDO='N' &&\
    export G_ACCOUNT="${G_ACCOUNT}" &&\
    GUILD_GITHUB_TOKEN="$(cat /run/secrets/github_token 2>/dev/null || true)" &&\
    export GUILD_GITHUB_TOKEN &&\
    ./guild-deploy.sh -b "${BRANCH}" -s pblcowx
