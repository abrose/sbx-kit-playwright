# syntax=docker/dockerfile:1
# The scripts of the kit. The folders land over /usr of the sandbox: a fixed mode keeps the umask of the checkout
# out of them.
FROM scratch
COPY --chmod=0755 files/ /
