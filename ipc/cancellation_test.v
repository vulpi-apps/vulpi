module ipc

fn test_reused_cancellation_id_is_evicted_in_new_order() {
	mut r := new_router()
	r.cancel('reused')
	r.cancel('oldest')
	r.clear_cancelled('reused')
	r.cancel('reused')
	for i in 0 .. max_cancelled_tombstones - 1 {
		r.cancel('other-${i}')
	}
	assert !r.is_cancelled('oldest')
	assert r.is_cancelled('reused')
	r.cancel('next')
	assert !r.is_cancelled('reused')
}

fn test_cancellation_order_stays_bounded_during_clear_churn() {
	mut r := new_router()
	r.cancel('keep')
	for i in 0 .. 5 * max_cancelled_tombstones {
		r.cancel('temporary-${i}')
		if i > 0 {
			r.clear_cancelled('temporary-${i - 1}')
		}
	}
	r.clear_cancelled('temporary-${5 * max_cancelled_tombstones - 1}')
	assert r.state.cancelled_order.len <= 2 * max_cancelled_tombstones
	assert r.state.cancelled.len == 1
	assert r.is_cancelled('keep')
	r.clear_cancelled('keep')
	assert r.state.cancelled_order.len == 0
}

fn test_cancellation_fifo_survives_compaction_and_duplicate_cancels() {
	mut r := new_router()
	for i in 0 .. 3 * max_cancelled_tombstones {
		r.cancel('id-${i}')
	}
	oldest := 2 * max_cancelled_tombstones
	r.cancel('id-${oldest}')
	r.clear_cancelled('id-${oldest + 1}')
	r.cancel('new')
	r.cancel('newer')
	assert !r.is_cancelled('id-${oldest}')
	assert !r.is_cancelled('id-${oldest + 1}')
	assert r.is_cancelled('id-${oldest + 2}')
	assert r.state.cancelled.len == max_cancelled_tombstones
}
