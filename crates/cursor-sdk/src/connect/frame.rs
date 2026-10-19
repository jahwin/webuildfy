use std::io::{Read, Write};

#[derive(Debug, Clone)]
pub struct StreamFrame {
    pub end: bool,
    pub payload: Vec<u8>,
}

pub fn frame_message(payload: &[u8]) -> Vec<u8> {
    let mut framed = Vec::with_capacity(5 + payload.len());
    framed.push(0);
    framed.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    framed.extend_from_slice(payload);
    framed
}

pub fn write_frame(writer: &mut dyn Write, end: bool, payload: &[u8]) -> std::io::Result<()> {
    let flags = if end { 0x02 } else { 0 };
    writer.write_all(&[flags])?;
    writer.write_all(&(payload.len() as u32).to_be_bytes())?;
    if !payload.is_empty() {
        writer.write_all(payload)?;
    }
    Ok(())
}

pub fn read_frame(reader: &mut dyn Read) -> std::io::Result<Option<StreamFrame>> {
    let mut header = [0u8; 5];
    let mut filled = 0;
    while filled < header.len() {
        match reader.read(&mut header[filled..]) {
            Ok(0) if filled == 0 => return Ok(None),
            Ok(0) => {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::UnexpectedEof,
                    "stream ended mid-frame",
                ));
            }
            Ok(count) => filled += count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        }
    }
    let flags = header[0];
    let length = u32::from_be_bytes([header[1], header[2], header[3], header[4]]) as usize;
    if flags & !0x02 != 0 || length > 64 * 1024 * 1024 {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "invalid or oversized stream frame",
        ));
    }
    let mut payload = vec![0u8; length];
    if length > 0 {
        reader.read_exact(&mut payload)?;
    }
    Ok(Some(StreamFrame {
        end: flags & 0x02 != 0,
        payload,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_incomplete_and_oversized_frames() {
        assert!(read_frame(&mut &b"\0\0"[..]).is_err());
        assert!(read_frame(&mut &b"\0\x7f\xff\xff\xff"[..]).is_err());
        assert!(read_frame(&mut &b"\0\0\0\0\x03ab"[..]).is_err());
    }
}
