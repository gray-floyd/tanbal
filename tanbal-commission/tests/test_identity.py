from tanbal_commission import identity


def test_ulid_is_26_crockford_chars():
    u = identity.new_ulid(now_ms=0, rand_bytes=b"\x00" * 10)
    assert len(u) == 26
    assert all(c in identity.CROCKFORD for c in u)


def test_ulid_encodes_timestamp_order():
    early = identity.new_ulid(now_ms=1, rand_bytes=b"\x00" * 10)
    later = identity.new_ulid(now_ms=2, rand_bytes=b"\x00" * 10)
    assert later > early  # ULIDs sort by time


def test_ulid_unique():
    assert identity.new_ulid() != identity.new_ulid()


def test_register_creates_device_file(tmp_path):
    p = tmp_path / "device.json"
    device = identity.register(p)
    assert p.is_file()
    assert device["schema_version"] == identity.SCHEMA_VERSION
    assert len(device["robot_id"]) == 26


def test_register_is_idempotent(tmp_path):
    p = tmp_path / "device.json"
    first = identity.register(p)
    second = identity.register(p)
    assert first["robot_id"] == second["robot_id"]


def test_load_device_absent(tmp_path):
    assert identity.load_device(tmp_path / "nope.json") is None
