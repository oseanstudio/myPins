// SPDX-License-Identifier: AGPL-3.0-or-later
// The context is private to one capture. No DOM, network or file APIs.
function newConversion(maximum) {
    const mux = new muxjs.mp4.Transmuxer({remux:true});
    const pieces = [];
    let length = 0;
    function append(bytes) {
        if (!bytes || !bytes.length || bytes.length > maximum - length) throw new Error("Invalid stream size");
        length += bytes.length;
        pieces.push(bytes);
    }
    mux.on("data", event => {
        if (!pieces.length) {
            // A fragmented VOD derives duration from the samples. mux.js writes
            // UINT32_MAX for an indefinite stream, which some readers display as 27h.
            const init = event.initSegment;
            const view = new DataView(init.buffer, init.byteOffset, init.byteLength);
            function visit(start,end) {
                for (let i=start; i+8<=end;) {
                    const size=view.getUint32(i);
                    if (size<8 || size>end-i) throw new Error("Invalid initialization segment");
                    const type=String.fromCharCode(...init.subarray(i+4,i+8));
                    if (["moov","trak","mdia"].includes(type)) visit(i+8,i+size);
                    if (["mvhd","mdhd","tkhd"].includes(type) && init[i+8]===0) {
                        const field=i+(type==="tkhd"?28:24);
                        if (field+4<=i+size && view.getUint32(field)===0xffffffff) view.setUint32(field,0);
                    }
                    i+=size;
                }
            }
            visit(0,init.byteLength);
            append(init);
        }
        append(event.data);
    });
    return {
        add: function (bytes) {
            mux.push(bytes);
            mux.flush();
            return length;
        },
        finish: function () {
            const result = new Uint8Array(length);
            let offset = 0;
            for (const bytes of pieces) {
                result.set(bytes,offset);
                offset += bytes.length;
            }
            return result;
        }
    };
}