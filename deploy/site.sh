#!/usr/bin/env bash
# Sourced by the deploy scripts: a site's values, the names and IDs of a VM REX Web runs on, which this repository
# never holds. They are in deploy/sites/<site>.env, which git ignores, fetched once from the private Cloud Storage
# folder REX_WEB_SITE names when there is no copy here. A site file sets:
#
#   PROJECT=     the Google Cloud project the VM is in
#   ZONE=        the VM's zone
#   VM=          the VM's name
#   HOST=        the name browsers reach REX Web by through the tunnel, which its install answers to
#   LOCAL_PORT=  the port the tunnel gives REX Web on a person's computer, one of its own for each site
load_site() {
    local site="${1:-}" here file name
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ ! "$site" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
        echo "Name a site: a site file in REX_WEB_SITE's folder, without its .env." >&2
        return 1
    fi
    file="$here/sites/$site.env"
    if [[ ! -f "$file" ]]; then
        if [[ -z "${REX_WEB_SITE:-}" ]]; then
            echo "No $file: set REX_WEB_SITE to the private gs:// folder that holds the site files." >&2
            return 1
        fi
        install -d -m 0700 "$here/sites"
        gcloud storage cp "${REX_WEB_SITE%/}/$site.env" "$file"
    fi
    set -a
    # shellcheck source=/dev/null
    . "$file"
    set +a
    for name in PROJECT ZONE VM HOST LOCAL_PORT; do
        if [[ -z "${!name:-}" ]]; then
            echo "$file sets no $name." >&2
            return 1
        fi
    done
}
