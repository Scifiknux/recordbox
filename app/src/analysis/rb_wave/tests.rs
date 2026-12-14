use super::*;

#[test]
#[ignore = "read-only comparison with independently analysed audio and ANLZ files"]
fn waveform_measurements() {
    let list=std::fs::read_to_string(std::env::var("PREPDECK_ANLZ_PAIRS").unwrap()).unwrap();
    let rows:Vec<_>=list.lines().enumerate().collect();
    std::thread::scope(|s|{
        for chunk in rows.chunks(rows.len().div_ceil(5)){
            s.spawn(move || {
                for &(i,row) in chunk{
                    let (path,base)=row.split_once('\t').unwrap();
                    let d=crate::audio::decode_file(path).unwrap();
                    let decoded=super::super::rb_reader::for_analysis(&d);
                    let d=decoded.as_ref().unwrap_or(&d);
                    let sr=d.sr as usize;
                    let n=d.samples.len()/2;
                    let data=peaks(&d.samples,sr);
                    let size=(n*150).div_ceil(sr);
                    let (whole,normal)=overview(&data.bands);
                    let zoom=detail(&data.bands,size,normal);
                    let rgb=colour_bytes(&data.colour,size);
                    let pwv4=preview_bytes(&data.preview);
                    let norm=normal.map(u16::to_be_bytes);
                    let ext=crate::export::anlz::read_sections(&std::path::PathBuf::from(format!("{base}.EXT")));
                    let ex2=crate::export::anlz::read_sections(&std::path::PathBuf::from(format!("{base}.2EX")));
                    for (k,a) in [("PWV4",pwv4.as_flattened()),("PWV5",rgb.as_flattened()),("PWV6",whole.as_flattened()),("PWV7",zoom.as_flattened()),("PWVC",norm.as_flattened())] {
                        let Some(sec)=ext.get(k).or_else(||ex2.get(k)) else{continue;};
                        let h=u32::from_be_bytes(sec[4..8].try_into().unwrap()) as usize;
                        let b=&sec[h..];
                        let bad=a.iter().zip(b).filter(|(x,y)|x!=y).count()+a.len().abs_diff(b.len());
                        let first=a.iter().zip(b).position(|(x,y)|x!=y).unwrap_or(a.len().min(b.len()));
                        eprintln!("COMPARE {i} {sr} {n} {k} {} {} {bad} {first} {:?} {:?}",a.len(),b.len(),a.get(first..first+6),b.get(first..first+6));
                    }
                }
            });
        }
    });
}
