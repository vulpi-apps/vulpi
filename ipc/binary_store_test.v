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
