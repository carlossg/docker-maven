FROM TO_BE_REPLACED

COPY settings.xml /usr/share/maven/ref/
COPY maven-repository/ /usr/share/maven/ref/repository/
COPY pom.xml /tmp/pom.xml
COPY src/ /tmp/src
COPY resolve-dependencies.sh /usr/local/bin/resolve-dependencies.sh
RUN find /usr/share/maven/ref/repository -type f \( -name '*.lastUpdated' -o -name 'resolver-status.properties' \) -delete && \
    sh /usr/local/bin/resolve-dependencies.sh -f /tmp/pom.xml -s /usr/share/maven/ref/settings-docker.xml && \
    find /usr/share/maven/ref/repository -type f \( -name '*.lastUpdated' -o -name 'resolver-status.properties' \) -delete
