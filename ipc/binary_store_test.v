module ipc

fn test_binary_store_replaces_mapped_entry_after_first_is_removed() {
	mut store := new_binary_store(5)
	store.put(BinaryPayload{ id: 'a', data: '12'.bytes() })!
	store.put(BinaryPayload{ id: 'b', data: '345'.bytes() })!
	first := store.take('a')!
	assert first.data == '12'.bytes()
	assert store.total_bytes_used() == 3
	store.put(BinaryPayload{ id: 'b', data: 'new'.bytes() })!
	store.put(BinaryPayload{ id: 'c', data: '45'.bytes() })!
	assert store.total_bytes_used() == 5
	assert store.get('b')!.data == 'new'.bytes()
	store.delete('b')
	store.delete('b')
	assert store.total_bytes_used() == 2
	assert store.take('c')!.data == '45'.bytes()
	assert store.total_bytes_used() == 0
	assert store.put(first)! == 'vulpi://ipc-bin/a'
	assert store.take('a')! == first
}

fn test_binary_store_replacement_respects_combined_capacity() {
	mut store := new_binary_store(4)
	for id in ['a', 'b'] {
		store.put(BinaryPayload{ id: id, data: 'ok'.bytes() })!
	}
	for id in ['a', 'b'] {
		mut rejected := false
		store.put(BinaryPayload{ id: id, data: 'big'.bytes() }) or {
			rejected = err.msg().contains('capacity')
		}
		assert rejected
		assert store.get(id)!.data == 'ok'.bytes()
		assert store.total_bytes_used() == 4
	}
	store.put(BinaryPayload{ id: 'a', data: 'x'.bytes() })!
	assert store.total_bytes_used() == 3
	store.delete('a')
	assert store.take('b')!.data == 'ok'.bytes()
	assert store.total_bytes_used() == 0
}

fn test_binary_store_empty_key_never_matches_vacant_slot() {
	mut store := new_binary_store(1)
	mut missing := false
	store.get('') or { missing = err.msg().contains('unknown') }
	assert missing
	mut untaken := false
	store.take('') or { untaken = err.msg().contains('unknown') }
	assert untaken
	store.put(BinaryPayload{ id: 'empty' })!
	store.put(BinaryPayload{ id: 'other', data: [u8(1)] })!
	assert store.take('empty')!.data.len == 0
	assert store.total_bytes_used() == 1
}

fn test_binary_store_preserves_dotted_and_unicode_ids() ! {
	mut store := new_binary_store(1)
	for id in ['bench-4KiB', 'image.v1.png', '雪.🦊', 'a.', '.b'] {
		payload := BinaryPayload{ id: id, data: [u8(42)] }
		assert store.put(payload)! == 'vulpi://ipc-bin/${id}'
		assert store.take(id)! == payload
	}
}

fn test_binary_store_invalid_ids_leave_existing_transfer_unchanged() ! {
	mut store := new_binary_store(2)
	payload := BinaryPayload{ id: 'kept', data: [u8(42)] }
	store.put(payload)!
	for id in ['a/b', 'a\\b', '..', 'a..b', 'a.b..c', 'z'.repeat(128) + '..'] {
		mut rejected := false
		store.put(BinaryPayload{ id: id, data: [u8(1)] }) or {
			rejected = err.msg() == 'ipc: unsafe binary store id "${id}"'
		}
		assert rejected
		assert store.total_bytes_used() == 1
		assert store.get('kept')! == payload
	}
}

fn test_binary_store_rejects_blank_ids_before_storing() ! {
	mut store := new_binary_store(1)
	for id in ['', ' \t\n'] {
		mut rejected := false
		store.put(BinaryPayload{ id: id, data: [u8(1)] }) or {
			rejected = err.msg() == 'ipc: binary store id must not be empty'
		}
		assert rejected
		assert store.total_bytes_used() == 0
	}
}

fn test_binary_store_csprng_ids_and_generation_ttl_purge() ! {
	id1 := generate_binary_id()!
	id2 := generate_binary_id()!
	assert id1.len == 32
	assert id2.len == 32
	assert id1 != id2
	for ch in id1 {
		assert (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`)
	}

	mut store := new_binary_store(4096)
	rand_id, rand_uri := store.put_random('application/octet-stream', 'hello'.bytes(), {},
		1, true)!
	assert rand_id.len == 32
	assert rand_uri == 'vulpi://ipc-bin/${rand_id}'
	assert store.get_or_consume(rand_id)!.data == 'hello'.bytes()
	mut missing := false
	store.get(rand_id) or { missing = true }
	assert missing

	// Page-generation purge removes older generations while keeping current & untagged entries.
	store.put_for_generation(BinaryPayload{ id: 'gen1', data: 'aaa'.bytes() }, 1, false)!
	store.put_for_generation(BinaryPayload{ id: 'gen2', data: 'bbbb'.bytes() }, 2, false)!
	store.put(BinaryPayload{ id: 'untagged', data: 'cc'.bytes() })!
	assert store.total_bytes_used() == 9
	assert store.purge_before_generation(2) == 1
	assert store.total_bytes_used() == 6
	assert store.get('gen2')!.data == 'bbbb'.bytes()
	assert store.get('untagged')!.data == 'cc'.bytes()

	// TTL purge removes expired entries cleanly.
	store.store_payload(BinaryPayload{ id: 'old', data: '12345'.bytes() }, false, 2, 1000)!
	assert store.purge_expired_at(500, 1499) == 0
	assert store.purge_expired_at(500, 1500) == 1
	mut old_missing := false
	store.get('old') or { old_missing = true }
	assert old_missing
}
