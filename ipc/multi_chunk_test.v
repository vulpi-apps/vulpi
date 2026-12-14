module ipc

fn test_assembly_ordered_prefix_and_out_of_order_tail() ! {
	payload := BinaryPayload{
		id:   'mixed'
		data: 'abcdefghijk'.bytes()
	}
	chunks := chunk_binary_payload(payload, 2)!
	mut a := new_binary_assembler(payload.data.len)
	for index in [0, 1, 4, 2, 5] {
		step := a.add_chunk(chunks[index])!
		assert !step.complete
	}
	result := a.add_chunk(chunks[3])!
	assert result.complete
	assert result.payload.data == payload.data
	assert a.pending_count() == 0
}

fn test_assembly_duplicate_in_ordered_prefix_and_sparse_tail() ! {
	payload := BinaryPayload{
		id:   'duplicate'
		data: 'abcd'.bytes()
	}
	chunks := chunk_binary_payload(payload, 1)!
	mut a := new_binary_assembler(4)
	for index in [0, 2, 1] {
		step := a.add_chunk(chunks[index])!
		assert !step.complete
	}
	for index in [0, 2] {
		mut rejected := false
		a.add_chunk(chunks[index]) or { rejected = err.msg().contains('duplicate chunk') }
		assert rejected
	}
	done := a.add_chunk(chunks[3])!
	assert done.payload.data == payload.data
}

fn test_assembly_detached_data_survives_id_reuse() ! {
	mut a := new_binary_assembler(4)
	first := chunk_binary_payload(BinaryPayload{ id: 'reuse', data: 'abcd'.bytes() }, 2)!
	second := chunk_binary_payload(BinaryPayload{ id: 'reuse', data: '1234'.bytes() }, 2)!
	start := a.add_chunk(first[0])!
	assert !start.complete
	done := a.add_chunk(first[1])!
	restart := a.add_chunk(second[1])!
	assert !restart.complete
	second_done := a.add_chunk(second[0])!
	assert second_done.payload.data == '1234'.bytes()
	assert done.payload.data == 'abcd'.bytes()
}

fn test_assembly_excess_bytes_evict_incomplete_transfer() ! {
	mut a := new_binary_assembler(3)
	chunks := chunk_binary_payload(BinaryPayload{ id: 'limit', data: 'abcd'.bytes() }, 2)!
	start := a.add_chunk(BinaryChunk{ ...chunks[0], total_bytes: 3 })!
	assert !start.complete
	mut rejected := false
	a.add_chunk(BinaryChunk{ ...chunks[1], total_bytes: 3 }) or { rejected = err.msg().contains('exceeds max_bytes') }
	assert rejected
	assert a.pending_count() == 0
}

fn test_assembly_concurrent_transfers_share_assembler() {
	mut a := new_binary_assembler(65536)
	mut workers := []thread bool{}
	for i in 0 .. 4 {
		workers << spawn fn (mut assembler BinaryAssembler, worker int) bool {
			payload := BinaryPayload{
				id:   'worker-${worker}'
				data: []u8{len: 65536, init: u8(index + worker)}
			}
			chunks := chunk_binary_payload(payload, 1024) or { return false }
			for _ in 0 .. 4 {
				for chunk in chunks {
					result := assembler.add_chunk(chunk) or { return false }
					if result.complete != chunk.is_last || (result.complete && result.payload.data != payload.data) {
						return false
					}
				}
			}
			return true
		}(mut a, i)
	}
	for worker in workers {
		ok := worker.wait()
		assert ok
	}
	assert a.pending_count() == 0
}
