#pragma once
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <limits>
#include <memory>
#include <string>
#include <sstream>
#include <stdexcept>
#include <vector>
#include <zlib.h>

namespace rs {
// Small streaming ZIP writer. Files are deflated independently. ZIP64 central
// directory offsets allow photo sets to cross 4 GiB without buffering them.
// Individual photos / frame buffers and mesh parts are capped below 4 GiB.
class StreamZip {
    static constexpr uint32_t max32=UINT32_MAX;
    struct Entry {
        std::string name;
        uint64_t offset=0;
        uint32_t crc=0, size=0, packed=0;
        bool compress=false;
    };
    std::ofstream out;
    std::vector<Entry> list;
    z_stream stream{};
    bool open=false, deflating=false;
    std::array<unsigned char,64*1024> buffer{};
    uint64_t where() {return uint64_t(out.tellp());}
    void put(uint64_t value,int width=4) {
        for(int i=0;i<width;i++) out.put(char((value>>(8*i))&255));
    }
    void header(const Entry& e,bool central) {
        const bool large=central && e.offset>=max32;
        put(central?0x02014b50:0x04034b50);
        if(central) put(45,2);
        put(large?45:20,2);put(0x0800,2);put(e.compress?8:0,2);put(0,2);put(33,2);
        put(e.crc);put(e.packed);put(e.size);
        put(e.name.size(),2);put(large?12:0,2);
        if(central) {
            put(0,2);put(0,2);put(0,2);put(0);put(large?max32:e.offset);
        }
        out.write(e.name.data(),e.name.size());
        if(large) {put(1,2);put(8,2);put(e.offset,8);}
    }
    void compress(int mode) {
        int result=Z_OK;
        do {
            stream.next_out=buffer.data();
            stream.avail_out=uInt(buffer.size());
            result=deflate(&stream,mode);
            if(result!=Z_OK && result!=Z_STREAM_END) throw std::runtime_error("deflate");
            out.write(reinterpret_cast<const char*>(buffer.data()),buffer.size()-stream.avail_out);
        } while(stream.avail_in || (mode==Z_FINISH && result!=Z_STREAM_END));
    }
public:
    explicit StreamZip(const char *path):out(path,std::ios::binary) {
        out.exceptions(std::ios::failbit|std::ios::badbit);
    }
    ~StreamZip() {if(deflating) deflateEnd(&stream);}
    StreamZip(const StreamZip&)=delete;
    StreamZip& operator=(const StreamZip&)=delete;
    void begin(const std::string& name,bool compressed=true) {
        if(open || name.empty() || name.size()>=65535 || name[0]=='/' ||
           name.find("..")!=std::string::npos || name.find('\\')!=std::string::npos)
            throw std::runtime_error("Invalid member");
        list.push_back(Entry{name,where(),0,0,0,compressed});
        header(list.back(),false);
        if(compressed) {
            stream={};
            if(deflateInit2(&stream,3,Z_DEFLATED,-MAX_WBITS,8,Z_DEFAULT_STRATEGY)!=Z_OK)
                throw std::runtime_error("deflate init");
            deflating=true;
        }
        open=true;
    }
    void write(const void *src,size_t n) {
        if(!open || n>=max32-list.back().size) throw std::runtime_error("Member too large");
        if(!n) return;
        auto& e=list.back();
        auto data=static_cast<const unsigned char*>(src);
        e.crc=uint32_t(crc32(e.crc,data,uInt(n)));
        e.size+=uint32_t(n);
        if(!deflating) out.write(static_cast<const char*>(src),n);
        else {
            stream.next_in=const_cast<unsigned char*>(data);
            stream.avail_in=uInt(n);
            compress(Z_NO_FLUSH);
        }
    }
    void text(const std::string& value){write(value.data(),value.size());}
    void flush(std::ostringstream& s) {text(s.str());s.str("");s.clear();}
    void end() {
        if(!open) throw std::runtime_error("Member not open");
        if(deflating) {
            compress(Z_FINISH);
            deflateEnd(&stream);
            deflating=false;
        }
        auto& entry=list.back();
        uint64_t cursor=where(),delta=cursor-entry.offset-30-entry.name.size();
        if(delta>=max32) throw std::runtime_error("Member too large");
        entry.packed=uint32_t(delta);
        out.seekp(entry.offset);
        header(entry,false);
        out.seekp(cursor);
        open=false;
    }
    void finish() {
        if(open || list.empty()) throw std::runtime_error("Archive incomplete");
        const auto start=where();
        for(const auto& e:list) header(e,true);
        const auto cursor=where(),size=cursor-start;
        if(start>=max32 || size>=max32 || list.size()>=65535) {
            put(0x06064b50);put(44,8);put(45,2);put(45,2);put(0);put(0);
            put(list.size(),8);put(list.size(),8);put(size,8);put(start,8);
            put(0x07064b50);put(0);put(cursor,8);put(1);
        }
        put(0x06054b50);put(0,2);put(0,2);
        put(std::min<size_t>(list.size(),65535),2);put(std::min<size_t>(list.size(),65535),2);
        put(std::min<uint64_t>(size,max32));put(std::min<uint64_t>(start,max32));put(0,2);
        out.close();
    }
};
}
