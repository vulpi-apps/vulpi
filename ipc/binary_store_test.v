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
