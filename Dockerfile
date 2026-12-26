# The image contains PostgreSQL, Flyway and the script that compares the databases.

# PostgreSQL version from .env.
ARG POSTGRES_IMAGE

# The Flyway image is only used to copy files from.
FROM flyway/flyway:12.11.0 AS flyway

# The final image starts from PostgreSQL.
FROM ${POSTGRES_IMAGE}

# Add Flyway and Java, which Flyway needs to run.
COPY --from=flyway /opt/java/openjdk /opt/java/openjdk
COPY --from=flyway /flyway /flyway
ENV JAVA_HOME=/opt/java/openjdk

# Check that Java works. This stops the build for unsupported images, such as Alpine.
RUN ["/opt/java/openjdk/bin/java", "-version"]

# Add the script. Remove Windows line endings, which would break it.
COPY verify.sh /verify.sh
RUN sed -i 's/\r$//' /verify.sh

# PostgreSQL refuses to run as root.
USER postgres

# Run the script when the container starts.
ENTRYPOINT ["bash", "/verify.sh"]
