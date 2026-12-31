`timescale 1ns / 1ps

// uart_image_bridge
//
// Sits between uart_rx and image_buffer. Watches the incoming byte stream
// for a fixed sync byte (0xAA) that marks "a new 784-byte image starts now."
// On seeing it, pulses img_start (resets image_buffer's write index), then
// treats every subsequent byte as pixel data until 784 bytes have landed,
// after which it goes back to waiting for the next sync byte.
//
// Why a sync byte instead of just counting 784 bytes forever: if a byte
// ever gets dropped/corrupted on the wire, a pure counter desyncs silently
// and every frame after that is garbage. This version self-recovers - it
// just waits for the next 0xAA and resumes correctly.

module uart_image_bridge (
    input  wire        clk,
    input  wire        rst_n,

    // From uart_rx
    input  wire [7:0]  rx_data,
    input  wire        rx_data_valid,

    // To image_buffer
    output reg          img_start,
    output reg          write_en,
    output reg  [7:0]   data_in,

    // From image_buffer - used only to generate a clean frame_done pulse
    input  wire         image_ready,

    // Status / debug
    output reg           frame_done,   // 1-cycle pulse once a full 784-byte frame has landed
    output reg  [9:0]    byte_count    // running count within the current frame, 0-783
);

    localparam [7:0] SYNC_BYTE = 8'hAA;

    localparam ST_WAIT_SYNC = 1'b0;
    localparam ST_RECEIVE   = 1'b1;

    reg st;
    reg image_ready_prev;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st               <= ST_WAIT_SYNC;
            img_start        <= 1'b0;
            write_en         <= 1'b0;
            data_in          <= 8'd0;
            byte_count       <= 10'd0;
            frame_done       <= 1'b0;
            image_ready_prev <= 1'b0;
        end else begin
            // Everything below is a single-cycle pulse by default
            img_start  <= 1'b0;
            write_en   <= 1'b0;
            frame_done <= 1'b0;

            // Edge-detect image_buffer's image_ready -> clean one-cycle frame_done pulse
            image_ready_prev <= image_ready;
            if (image_ready && !image_ready_prev)
                frame_done <= 1'b1;

            case (st)
                ST_WAIT_SYNC: begin
                    if (rx_data_valid && rx_data == SYNC_BYTE) begin
                        img_start  <= 1'b1;   // image_buffer resets its write index on this pulse
                        byte_count <= 10'd0;
                        st         <= ST_RECEIVE;
                    end
                    // any other byte while idle is ignored (treated as line noise / desync)
                end

                ST_RECEIVE: begin
                    if (rx_data_valid) begin
                        write_en <= 1'b1;
                        data_in  <= rx_data;

                        if (byte_count == 10'd783) begin
                            st <= ST_WAIT_SYNC;   // 784th byte just captured, frame complete
                        end else begin
                            byte_count <= byte_count + 10'd1;
                        end
                    end
                    // NOTE: we do NOT watch for 0xAA here on purpose - a pixel value
                    // of 0xAA (170) is completely legal mid-frame and must not be
                    // mistaken for a new sync byte.
                end

                default: st <= ST_WAIT_SYNC;
            endcase
        end
    end

endmodule