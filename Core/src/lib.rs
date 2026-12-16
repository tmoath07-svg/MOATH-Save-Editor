//! Format-agnostic, read-only save-file inspection primitives.

/// Basic metadata about a byte buffer. This does not identify or modify a game format.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileSummary {
    pub length: usize,
    pub first_bytes: Vec<u8>,
}

/// Inspect a buffer without changing it.
pub fn summarize(data: &[u8], preview_len: usize) -> FileSummary {
    let end = data.len().min(preview_len);
    FileSummary {
        length: data.len(),
        first_bytes: data[..end].to_vec(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn summary_does_not_change_input() {
        let input = [0x41, 0x42, 0x43, 0x44];
        let before = input;
        let result = summarize(&input, 2);

        assert_eq!(result.length, 4);
        assert_eq!(result.first_bytes, vec![0x41, 0x42]);
        assert_eq!(input, before);
    }

    #[test]
    fn preview_is_capped_to_file_length() {
        let result = summarize(&[1, 2], 16);
        assert_eq!(result.first_bytes, vec![1, 2]);
    }
}
