# Образ для запуска Qwen на CPU. Сборка из корня проекта на машине с исходным образом
# docker build -t devopsai-ollama-cpu:0.40.25 ollama
# Удалять CUDA в RUN бесполезно, её файлы остались бы в родительском слое.
FROM ollama/ollama:0.40.25 AS upstream

# Та же версия Ubuntu, что в официальном образе. Оставляем процессорные библиотеки
# для разных наборов инструкций x86, лицензии и корневые сертификаты для ollama pull.
FROM ubuntu:24.04
COPY --from=upstream /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=upstream /usr/bin/ollama /usr/bin/ollama
# В 0.40.25 llama-server, библиотеки CPU и лицензии лежат на верхнем уровне.
# cp -a сохраняет ссылки на версии библиотек. Подкаталоги GPU в слой не попадают.
RUN --mount=type=bind,from=upstream,source=/usr/lib/ollama,target=/upstream \
    mkdir -p /usr/lib/ollama && \
    find /upstream -maxdepth 1 ! -type d -exec cp -a -t /usr/lib/ollama {} + && \
    test -x /usr/lib/ollama/llama-server
ENV OLLAMA_HOST=0.0.0.0:11434
EXPOSE 11434
ENTRYPOINT ["/usr/bin/ollama"]
CMD ["serve"]
