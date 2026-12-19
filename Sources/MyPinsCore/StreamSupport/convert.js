// SPDX-License-Identifier: AGPL-3.0-or-later
// A fresh, private JSContext per movie. Only mux.js output enters the box reader.
function newConversion(maximum) {
    const mux = new muxjs.mp4.Transmuxer({remux:true});
    const data = [], tracks = new Map();
    let ftyp, mvhd, length = 0;
    function check(ok) { if (!ok) throw Error("Unsupported mux layout"); }
    function view(a) { return new DataView(a.buffer,a.byteOffset,a.length); }
    function u32(a,i) { return view(a).getUint32(i); }
    function set(a,i,n) {
        check(n>=0 && n<=0xffffffff);
        view(a).setUint32(i,n);
    }
    function boxes(a,start=8) {
        const list=[];
        for (let i=start;i<a.length;) {
            const size=u32(a,i);
            check(size>=8 && size<=a.length-i);
            list.push({type:String.fromCharCode(...a.subarray(i+4,i+8)), bytes:a.subarray(i,i+size)});
            i+=size;
        }
        return list;
    }
    function child(a,name) { return boxes(a).find(b=>b.type===name).bytes; }
    function join(parts) {
        const size=parts.reduce((sum,a)=>sum+a.length,0);
        check(size<=maximum);
        const result=new Uint8Array(size);
        let offset=0;
        for (const part of parts) { result.set(part,offset); offset+=part.length; }
        return result;
    }
    function box(name,...parts) {
        const result=join([new Uint8Array(8),...parts]);
        set(result,0,result.length);
        for(let i=0;i<4;i++) result[4+i]=name.charCodeAt(i);
        return result;
    }
    function table(name,width,values) {
        const payload=new Uint8Array((name==="stsz"?12:8)+4*values.length);
        const offset=payload.length-4*values.length;
        set(payload,offset-4,values.length/width);
        values.forEach((value,i)=>set(payload,offset+4*i,value));
        return box(name,payload);
    }
    function repeat(list,value) {
        if (list.length && list[list.length-1]===value) list[list.length-2]++;
        else list.push(1,value);
    }
    // mux.js emits independent audio and video fragments with repeated
    // sequence numbers. Build ordinary sample tables for seekable local playback.
    mux.on("data",event=>{
        if (!ftyp) {
            const header=boxes(event.initSegment,0);
            ftyp=header.find(b=>b.type==="ftyp").bytes;
            length=ftyp.length;
            const moov=header.find(b=>b.type==="moov").bytes;
            mvhd=child(moov,"mvhd");
            for (const b of boxes(moov).filter(b=>b.type==="trak")) {
                const tkhd=child(b.bytes,"tkhd"), mdia=child(b.bytes,"mdia");
                tracks.set(u32(tkhd,20),{tkhd,mdia,duration:0,times:[],offsets:[],sizes:[],sync:[],chunks:[],composition:[]});
            }
        }
        const parts=boxes(event.data,0);
        for(let i=0;i<parts.length;i+=2) {
            check(parts[i].type==="moof" && parts[i+1].type==="mdat");
            const traf=child(parts[i].bytes,"traf"), run=child(traf,"trun"), body=parts[i+1].bytes;
            const track=tracks.get(u32(child(traf,"tfhd"),12));
            const flags=u32(run,8), count=u32(run,12);
            check((flags===0x301 || flags===0xf01) && count>0 && track.sizes.length+count<1000000);
            track.offsets.push(length+8);
            track.chunks.push(track.offsets.length,count,1);
            let total=8;
            for(let n=0,pos=20;n<count;n++) {
                const duration=u32(run,pos), size=u32(run,pos+4);
                repeat(track.times,duration);
                track.duration+=duration;
                track.sizes.push(size);
                total+=size;
                if (flags===0xf01) {
                    if (!(u32(run,pos+8)&0x10000)) track.sync.push(track.sizes.length);
                    repeat(track.composition,u32(run,pos+12));
                    pos+=8;
                }
                pos+=8;
            }
            check(total===body.length && length+total<=maximum);
            length+=total;
            data.push(body);
        }
    });
    return {
        add(bytes) { mux.push(bytes); mux.flush(); return length; },
        finish() {
            check(tracks.size>0);
            const result=[];
            let duration=0;
            for(const t of tracks.values()) {
                const {tkhd,mdia}=t, mdhd=child(mdia,"mdhd"), minf=child(mdia,"minf");
                const scale=u32(mdhd,20), movieScale=u32(mvhd,20);
                check(t.duration>0 && scale>0 && movieScale>0);
                set(mdhd,24,t.duration);
                const time=Math.round(t.duration*movieScale/scale);
                set(tkhd,28,time);
                duration=Math.max(duration,time);
                const tables=[child(child(minf,"stbl"),"stsd"),table("stts",2,t.times)];
                if(t.composition.length) tables.push(table("ctts",2,t.composition),table("stss",1,t.sync));
                tables.push(table("stsc",3,t.chunks),table("stsz",1,t.sizes),table("stco",1,t.offsets));
                const info=boxes(minf).filter(b=>b.type!=="stbl").map(b=>b.bytes);
                result.push(box("trak",tkhd,box("mdia",mdhd,child(mdia,"hdlr"),box("minf",...info,box("stbl",...tables)))));
            }
            set(mvhd,24,duration);
            return join([ftyp,...data,box("moov",mvhd,...result)]);
        }
    };
}
