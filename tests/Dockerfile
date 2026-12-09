FROM TO_BE_REPLACED

COPY settings.xml /usr/share/maven/ref/
COPY pom.xml /tmp/pom.xml
COPY src/ /tmp/src
COPY resolve-dependencies.sh /usr/local/bin/resolve-dependencies.sh
RUN sh /usr/local/bin/resolve-dependencies.sh -f /tmp/pom.xml -s /usr/share/maven/ref/settings-docker.xml
