"""Read-only COS presigning shared by the managed API and the vocabulary function."""

import json
import re
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit
from uuid import UUID

from .errors import APIError

SLUG = re.compile(r"[a-z0-9][a-z0-9-]{0,120}")
OBJECT = re.compile(r"(?:clips/vocab-[a-z0-9-]{1,180}\.m4a|packs/[a-z0-9-]{1,121}\.zip)")


@dataclass(frozen=True)
class VocabularyCOS:
    bucket: str
    host: str
    version: str
    objects: frozenset[str]
    client: object
    account_id: UUID | None
    token: str | None

    def link(self, name: str):
        key = f"vocab/{self.version}/{name}"
        expiry = 3600 if name.startswith("packs/") else 600
        url = self.client.get_presigned_download_url(
            Bucket=self.bucket, Key=key, Expired=expiry, SignHost=True,
            Params={"x-cos-security-token": self.token} if self.token else {},
        )
        parsed = urlsplit(url)
        if parsed.scheme != "https" or parsed.netloc != self.host or parsed.path != f"/{key}":
            raise APIError(503, "VOCABULARY_COS_UNAVAILABLE", retryable=True)
        return url


def sign_links(signer, version: str, objects: list[str]):
    if version != signer.version or not set(objects).issubset(signer.objects):
        raise APIError(404, "VOCABULARY_COS_ASSET_NOT_FOUND")
    return {"version": signer.version, "links": {name: signer.link(name) for name in dict.fromkeys(objects)}}


def release_objects(index_path):
    index = json.loads(Path(index_path).read_text())
    version = index["version"]
    objects = frozenset(
        [f"clips/{name}" for name in index["clips"]]
        + [f"packs/{name}.zip" for name in index["packs"]]
    )
    if (index["schemaVersion"] != 1 or not SLUG.fullmatch(version) or not objects
            or any(not OBJECT.fullmatch(name) for name in objects)):
        raise ValueError("Vocabulary COS index contains an invalid object name")
    return version, objects


def make_signer(bucket, region, release, secret_id, secret_key, token=None, account_id=None):
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*-[0-9]+", bucket) or not SLUG.fullmatch(region):
        raise ValueError("Configure MOLA_VOCAB_COS_BUCKET and MOLA_VOCAB_COS_REGION")
    if not secret_id or not secret_key:
        raise ValueError("Configure the vocabulary COS signing credentials")

    from qcloud_cos import CosConfig, CosS3Client

    version, objects = release
    config = CosConfig(Region=region, SecretId=secret_id, SecretKey=secret_key,
                       Token=token, Scheme="https", SignHost=True)
    return VocabularyCOS(bucket, f"{bucket}.cos.{region}.myqcloud.com", version, objects,
                         CosS3Client(config), account_id, token)
