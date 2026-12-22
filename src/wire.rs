//! Framing shared with firmware/main/mic.c. Sync may follow arbitrary ROM boot text.
pub const PCM_BYTES: usize = 640;
pub const HELLO: &[u8] = b"shengjian-s3/1";
pub const MAX_FRAMES: u32 = 6000;
const MAGIC: &[u8] = b"SJ1~";

#[derive(Debug, PartialEq)]
pub struct Frame {
    pub kind: u8,
    pub flags: u8,
    pub session: u32,
    pub seq: u32,
    pub payload: Vec<u8>,
}

fn crc16(bytes: &[u8]) -> u16 {
    let mut crc = 0xffff_u16;
    for b in bytes {
        crc ^= (*b as u16) << 8;
        for _ in 0..8 {
            crc = (crc << 1) ^ if crc & 0x8000 != 0 { 0x1021 } else { 0 };
        }
    }
    crc
}

#[derive(Default)]
pub struct Decoder(Vec<u8>);
impl Decoder {
    pub fn push(&mut self, bytes: &[u8]) {
        self.0.extend_from_slice(bytes);
    }

    pub fn next(&mut self) -> Option<Result<Frame, ()>> {
        let buf = &mut self.0;
        if buf.len() < 4 {
            return None;
        }
        let Some(pos) = buf.windows(4).position(|v| v == MAGIC) else {
            buf.drain(..buf.len() - 3);
            return None;
        };
        buf.drain(..pos);
        if buf.len() < 18 {
            return None;
        }
        let n = u16::from_le_bytes([buf[6], buf[7]]) as usize;
        if n > PCM_BYTES {
            buf.drain(..1);
            return Some(Err(()));
        }
        if buf.len() < 18 + n {
            return None;
        }
        if crc16(&buf[4..16 + n]) != u16::from_le_bytes([buf[16 + n], buf[17 + n]]) {
            buf.drain(..1);
            return Some(Err(()));
        }
        let word = |i: usize| u32::from_le_bytes([buf[i], buf[i + 1], buf[i + 2], buf[i + 3]]);
        let frame = Frame {
            kind: buf[4],
            flags: buf[5],
            session: word(8),
            seq: word(12),
            payload: buf[16..16 + n].to_owned(),
        };
        buf.drain(..18 + n);
        Some(Ok(frame))
    }
}

#[cfg(test)]
pub(crate) fn make_frame(kind: u8, session: u32, seq: u32, body: &[u8]) -> Vec<u8> {
    let mut buf = Vec::from(MAGIC);
    buf.extend_from_slice(&[kind, 1]);
    buf.extend((body.len() as u16).to_le_bytes());
    buf.extend(session.to_le_bytes());
    buf.extend(seq.to_le_bytes());
    buf.extend(body);
    buf.extend(crc16(&buf[4..]).to_le_bytes());
    buf
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn crc_reference() {
        assert_eq!(crc16(b"123456789"), 0x29b1);
    }
    #[test]
    fn arbitrary_fragmentation() {
        let mut stream = b"ESP-ROM:esp32s3\r\nSJ".to_vec();
        stream.extend(make_frame(1, 0, 0, HELLO));
        stream.extend(make_frame(3, 76543, 42, &[243; PCM_BYTES]));
        for chunk in [1, 2, 3, 7, 17, 31, 64, 500, 2000] {
            let mut dec = Decoder::default();
            let mut frames = vec![];
            for data in stream.chunks(chunk) {
                dec.push(data);
                while let Some(frame) = dec.next() {
                    frames.push(frame.unwrap());
                }
            }
            assert_eq!(frames.len(), 2);
            assert_eq!(frames[0].payload, HELLO);
            assert_eq!((frames[1].session, frames[1].seq), (76543, 42));
            assert_eq!(frames[1].payload, [243; PCM_BYTES]);
        }
    }
    #[test]
    fn corruption_and_wrong_length_resync() {
        let mut bad = make_frame(3, 1, 2, &[7; PCM_BYTES]);
        bad[123] ^= 1;
        let mut corrupt_length = make_frame(2, 1, 0, &[]);
        corrupt_length[7] = 0xff;
        let mut dec = Decoder::default();
        dec.push(&bad);
        dec.push(&corrupt_length);
        dec.push(&make_frame(4, 1, 3, &[]));
        assert_eq!(dec.next(), Some(Err(())));
        assert_eq!(dec.next(), Some(Err(())));
        assert_eq!(dec.next().unwrap().unwrap().kind, 4);
        assert_eq!(dec.next(), None);
    }
}
